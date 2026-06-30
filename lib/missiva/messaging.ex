defmodule Missiva.Messaging do
  @moduledoc """
  Canonical messages and their delivery lifecycle. Stores only metadata and a
  masked recipient — never message content or the full recipient.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Missiva.Accounts.ApiKey
  alias Missiva.Accounts.Tenant
  alias Missiva.Channels.Type
  alias Missiva.Errors
  alias Missiva.Messaging.DeliveryEvent
  alias Missiva.Messaging.DispatchWorker
  alias Missiva.Messaging.Message
  alias Missiva.Repo
  alias Missiva.Vault

  @default_list_limit 50

  @spec create_message(Tenant.t(), ApiKey.t(), map()) :: {:ok, Message.t()} | Errors.t(map())
  def create_message(%Tenant{} = tenant, %ApiKey{} = api_key, attrs) do
    case fetch_by_idempotency(tenant, attrs[:idempotency_key]) do
      {:ok, message} ->
        {:ok, message}

      :error ->
        chain = build_chain(attrs)

        with :ok <- validate_chain(chain) do
          insert_message(tenant, api_key, attrs, chain)
        end
    end
  end

  @spec get_message(Tenant.t(), binary()) :: {:ok, Message.t()} | {:error, :not_found}
  def get_message(%Tenant{id: tenant_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      events = from(e in DeliveryEvent, order_by: [asc: e.occurred_at, asc: e.inserted_at])

      Message
      |> where([m], m.id == ^id and m.tenant_id == ^tenant_id)
      |> preload([:fallback_to, delivery_events: ^events])
      |> Repo.one()
      |> case do
        nil -> {:error, :not_found}
        message -> {:ok, message}
      end
    else
      :error -> {:error, :not_found}
    end
  end

  @spec get_message_by_provider_id(String.t()) :: {:ok, Message.t()} | {:error, :not_found}
  def get_message_by_provider_id(provider_message_id) do
    case Repo.get_by(Message, provider_message_id: provider_message_id) do
      nil -> {:error, :not_found}
      message -> {:ok, message}
    end
  end

  @spec fetch_message(binary()) :: {:ok, Message.t()} | {:error, :not_found}
  def fetch_message(id) do
    case Repo.get(Message, id) do
      nil -> {:error, :not_found}
      message -> {:ok, message}
    end
  end

  @spec list_messages(Tenant.t(), keyword()) :: [Message.t()]
  def list_messages(%Tenant{id: tenant_id}, opts \\ []) do
    limit = Keyword.get(opts, :limit, @default_list_limit)

    Message
    |> where([m], m.tenant_id == ^tenant_id)
    |> order_by([m], desc: m.inserted_at)
    |> limit(^limit)
    |> Repo.all()
  end

  @spec record_event(Message.t(), map()) :: {:ok, Message.t()} | Errors.t(map())
  def record_event(%Message{} = message, attrs) do
    event_attrs = Map.put_new(attrs, :occurred_at, now())

    Multi.new()
    |> Multi.insert(
      :event,
      DeliveryEvent.changeset(Ecto.build_assoc(message, :delivery_events), event_attrs)
    )
    |> Multi.update(:message, Message.status_changeset(message, attrs))
    |> Repo.transaction()
    |> case do
      {:ok, %{message: message}} ->
        {:ok, message}

      {:error, _step, %Ecto.Changeset{} = changeset, _changes} ->
        Errors.handle_changeset_error({:error, changeset})
    end
  end

  @spec advance_to_fallback(Message.t(), term(), [map()], non_neg_integer()) ::
          {:ok, Message.t()} | Errors.t(map())
  def advance_to_fallback(%Message{} = message, reason, chain, next) do
    next_step = Enum.at(chain, next)

    Multi.new()
    |> Multi.insert(:event, failure_event(message, reason))
    |> Multi.update(
      :message,
      Message.fallback_changeset(message, %{
        channel: next_step["channel"],
        recipient: next_step["recipient"]
      })
    )
    |> Oban.insert(:dispatch, fn %{message: message} ->
      DispatchWorker.new(dispatch_args(message.id, chain, next))
    end)
    |> Repo.transaction()
    |> transition_result()
  end

  @spec fork_to_fallback(Message.t(), term(), [map()], non_neg_integer()) ::
          {:ok, Message.t()} | Errors.t(map())
  def fork_to_fallback(%Message{} = message, reason, chain, next) do
    next_step = Enum.at(chain, next)

    forked = %Message{
      tenant_id: message.tenant_id,
      api_key_id: message.api_key_id,
      fallback_of_id: message.id
    }

    Multi.new()
    |> Multi.insert(:event, failure_event(message, reason))
    |> Multi.update(
      :previous,
      Message.status_changeset(message, %{status: :failed, failure_reason: format(reason)})
    )
    |> Multi.insert(
      :message,
      Message.create_changeset(forked, %{
        channel: next_step["channel"],
        recipient: next_step["recipient"]
      })
    )
    |> Multi.insert(:new_event, fn %{message: forked} ->
      DeliveryEvent.changeset(Ecto.build_assoc(forked, :delivery_events), %{
        status: :queued,
        channel: forked.channel,
        occurred_at: now()
      })
    end)
    |> Oban.insert(:dispatch, fn %{message: forked} ->
      DispatchWorker.new(dispatch_args(forked.id, chain, next))
    end)
    |> Repo.transaction()
    |> transition_result()
  end

  defp fetch_by_idempotency(_tenant, nil), do: :error

  defp fetch_by_idempotency(%Tenant{id: tenant_id}, idempotency_key) do
    case Repo.get_by(Message, tenant_id: tenant_id, idempotency_key: idempotency_key) do
      nil -> :error
      message -> {:ok, message}
    end
  end

  defp insert_message(tenant, api_key, attrs, chain) do
    Multi.new()
    |> Multi.insert(:message, fn _changes ->
      tenant
      |> Ecto.build_assoc(:messages)
      |> Map.put(:api_key_id, api_key.id)
      |> Message.create_changeset(attrs)
    end)
    |> Multi.insert(:event, fn %{message: message} ->
      DeliveryEvent.changeset(Ecto.build_assoc(message, :delivery_events), %{
        status: :queued,
        channel: message.channel,
        occurred_at: now()
      })
    end)
    |> Oban.insert(:dispatch, fn %{message: message} ->
      DispatchWorker.new(dispatch_args(message.id, chain, 0))
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{message: message}} ->
        {:ok, message}

      {:error, :message, %Ecto.Changeset{} = changeset, _changes} ->
        resolve_insert_conflict(tenant, attrs, changeset)

      {:error, _step, %Ecto.Changeset{} = changeset, _changes} ->
        Errors.handle_changeset_error({:error, changeset})
    end
  end

  defp resolve_insert_conflict(tenant, attrs, changeset) do
    with key when not is_nil(key) <- attrs[:idempotency_key],
         {:ok, message} <- fetch_by_idempotency(tenant, key) do
      {:ok, message}
    else
      _ -> Errors.handle_changeset_error({:error, changeset})
    end
  end

  defp failure_event(message, reason) do
    DeliveryEvent.changeset(Ecto.build_assoc(message, :delivery_events), %{
      status: :failed,
      channel: message.channel,
      provider_raw_status: format(reason),
      occurred_at: now()
    })
  end

  defp transition_result({:ok, %{message: message}}), do: {:ok, message}

  defp transition_result({:error, _step, %Ecto.Changeset{} = changeset, _changes}) do
    Errors.handle_changeset_error({:error, changeset})
  end

  defp build_chain(attrs) do
    primary =
      normalize_step(%{
        "channel" => attrs[:channel],
        "recipient" => attrs[:recipient],
        "content" => attrs[:content]
      })

    fallback =
      attrs
      |> Map.get(:fallback)
      |> List.wrap()
      |> Enum.map(&normalize_step/1)

    [primary | fallback]
  end

  defp normalize_step(step) do
    %{
      "channel" => to_channel_string(step_get(step, :channel)),
      "recipient" => step_get(step, :recipient),
      "content" => step_get(step, :content),
      "new_message" => step_get(step, :new_message) == true
    }
  end

  defp step_get(step, key), do: Map.get(step, key) || Map.get(step, to_string(key))

  defp to_channel_string(nil), do: nil
  defp to_channel_string(channel), do: to_string(channel)

  defp validate_chain(chain) do
    cap = chain_cap()

    cond do
      length(chain) > cap ->
        {:error, :unprocessable_entity, %{fallback: ["exceeds the maximum depth of #{cap}"]}}

      Enum.any?(tl(chain), &invalid_step?/1) ->
        {:error, :unprocessable_entity,
         %{fallback: ["each step needs a known channel and a recipient"]}}

      true ->
        :ok
    end
  end

  defp invalid_step?(step) do
    step["channel"] not in channel_strings() or
      blank?(step["recipient"]) or
      (step["new_message"] and is_nil(step["content"]))
  end

  defp channel_strings, do: Enum.map(Type.values(), &to_string/1)

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false

  defp chain_cap, do: Application.get_env(:missiva, :fallback_max_depth, 3)

  defp dispatch_args(message_id, chain, cursor) do
    payload =
      %{"chain" => chain, "cursor" => cursor}
      |> Jason.encode!()
      |> Vault.encrypt!()
      |> Base.encode64()

    %{"message_id" => message_id, "payload" => payload}
  end

  defp format(reason) when is_binary(reason), do: reason
  defp format(reason), do: inspect(reason)

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
