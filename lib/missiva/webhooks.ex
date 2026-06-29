defmodule Missiva.Webhooks do
  @moduledoc """
  Tenant callback targets for inbound messages (and, later, status updates).
  """

  import Ecto.Query

  require Logger

  alias Missiva.Accounts.Tenant
  alias Missiva.Errors
  alias Missiva.Repo
  alias Missiva.Webhooks.Signature
  alias Missiva.Webhooks.Webhook

  @spec list_webhooks(Tenant.t()) :: [Webhook.t()]
  def list_webhooks(%Tenant{id: tenant_id}) do
    Webhook
    |> where([w], w.tenant_id == ^tenant_id)
    |> order_by([w], asc: w.type)
    |> Repo.all()
  end

  @spec get_webhook(Tenant.t(), binary()) :: {:ok, Webhook.t()} | {:error, :not_found}
  def get_webhook(%Tenant{id: tenant_id}, id) do
    case Repo.get_by(Webhook, id: id, tenant_id: tenant_id) do
      nil -> {:error, :not_found}
      webhook -> {:ok, webhook}
    end
  end

  @spec fetch_webhook(Tenant.t(), atom()) :: {:ok, Webhook.t()} | {:error, :not_found}
  def fetch_webhook(%Tenant{id: tenant_id}, type) do
    case Repo.get_by(Webhook, tenant_id: tenant_id, type: type) do
      nil -> {:error, :not_found}
      webhook -> {:ok, webhook}
    end
  end

  @spec create_webhook(Tenant.t(), map()) :: {:ok, Webhook.t()} | Errors.t(map())
  def create_webhook(%Tenant{} = tenant, attrs) do
    tenant
    |> Ecto.build_assoc(:webhooks)
    |> Webhook.changeset(attrs)
    |> Repo.insert()
    |> Errors.handle_changeset_error()
  end

  @spec update_webhook(Webhook.t(), map()) :: {:ok, Webhook.t()} | Errors.t(map())
  def update_webhook(%Webhook{} = webhook, attrs) do
    webhook
    |> Webhook.changeset(attrs)
    |> Repo.update()
    |> Errors.handle_changeset_error()
  end

  @spec rotate_secret(Webhook.t()) :: {:ok, Webhook.t()} | Errors.t(map())
  def rotate_secret(%Webhook{} = webhook) do
    webhook
    |> Webhook.rotate_secret_changeset()
    |> Repo.update()
    |> Errors.handle_changeset_error()
  end

  @spec delete_webhook(Webhook.t()) :: {:ok, Webhook.t()} | Errors.t(map())
  def delete_webhook(%Webhook{} = webhook) do
    webhook
    |> Repo.delete()
    |> Errors.handle_changeset_error()
  end

  @spec deliver(Webhook.t(), map(), integer()) :: :ok
  def deliver(%Webhook{enabled: true} = webhook, payload, timestamp) do
    body = Jason.encode!(payload)

    options =
      [
        body: body,
        headers: [
          {"content-type", "application/json"},
          {Signature.header(), Signature.sign(webhook.secret, timestamp, body)}
        ],
        retry: false
      ] ++ Application.get_env(:missiva, :webhook_req_options, [])

    case Req.post(webhook.url, options) do
      {:ok, %Req.Response{status: status}} when status in 200..299 ->
        :ok

      other ->
        Logger.warning("webhook delivery to #{webhook.url} failed: #{inspect(other)}")
        :ok
    end
  end

  def deliver(%Webhook{}, _payload, _timestamp), do: :ok
end
