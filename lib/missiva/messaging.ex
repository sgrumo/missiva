defmodule Missiva.Messaging do
  @moduledoc """
  Canonical messages and their delivery lifecycle. Stores only metadata and a
  masked recipient — never message content or the full recipient.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Missiva.Accounts.ApiKey
  alias Missiva.Accounts.Tenant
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
      {:ok, message} -> {:ok, message}
      :error -> insert_message(tenant, api_key, attrs)
    end
  end

  @spec get_message(Tenant.t(), binary()) :: {:ok, Message.t()} | {:error, :not_found}
  def get_message(%Tenant{id: tenant_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      events = from(e in DeliveryEvent, order_by: [asc: e.occurred_at, asc: e.inserted_at])

      Message
      |> where([m], m.id == ^id and m.tenant_id == ^tenant_id)
      |> preload(delivery_events: ^events)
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

  defp fetch_by_idempotency(_tenant, nil), do: :error

  defp fetch_by_idempotency(%Tenant{id: tenant_id}, idempotency_key) do
    case Repo.get_by(Message, tenant_id: tenant_id, idempotency_key: idempotency_key) do
      nil -> :error
      message -> {:ok, message}
    end
  end

  defp insert_message(tenant, api_key, attrs) do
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
        occurred_at: now()
      })
    end)
    |> Oban.insert(:dispatch, fn %{message: message} ->
      DispatchWorker.new(dispatch_args(message, attrs))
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

  defp dispatch_args(message, attrs) do
    payload =
      %{"recipient" => attrs[:recipient], "content" => attrs[:content]}
      |> Jason.encode!()
      |> Vault.encrypt!()
      |> Base.encode64()

    %{
      "message_id" => message.id,
      "channel" => Atom.to_string(message.channel),
      "payload" => payload
    }
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
