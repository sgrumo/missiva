defmodule Missiva.Channels do
  @moduledoc """
  Channel configuration: tenant-scoped channel settings and the platform-owned
  provider credentials used to reach each channel.
  """

  import Ecto.Query

  alias Missiva.Accounts.Tenant
  alias Missiva.Channels.ChannelConfig
  alias Missiva.Channels.ProviderCredential
  alias Missiva.Channels.Type
  alias Missiva.Errors
  alias Missiva.Repo

  @spec channel_types() :: [atom()]
  def channel_types, do: Type.values()

  @spec list_channel_configs(Tenant.t()) :: [ChannelConfig.t()]
  def list_channel_configs(%Tenant{id: tenant_id}) do
    ChannelConfig
    |> where([c], c.tenant_id == ^tenant_id)
    |> order_by([c], asc: c.channel)
    |> Repo.all()
  end

  @spec get_channel_config(Tenant.t(), binary()) ::
          {:ok, ChannelConfig.t()} | {:error, :not_found}
  def get_channel_config(%Tenant{id: tenant_id}, id) do
    case Repo.get_by(ChannelConfig, id: id, tenant_id: tenant_id) do
      nil -> {:error, :not_found}
      channel_config -> {:ok, channel_config}
    end
  end

  @spec fetch_channel_config(Tenant.t(), atom()) ::
          {:ok, ChannelConfig.t()} | {:error, :not_found}
  def fetch_channel_config(%Tenant{id: tenant_id}, channel) do
    case Repo.get_by(ChannelConfig, tenant_id: tenant_id, channel: channel) do
      nil -> {:error, :not_found}
      channel_config -> {:ok, channel_config}
    end
  end

  @spec dispatch_limit(binary(), atom()) ::
          {:limited, pos_integer(), pos_integer()} | :unlimited
  def dispatch_limit(tenant_id, channel) do
    case Repo.get_by(ChannelConfig, tenant_id: tenant_id, channel: channel) do
      %ChannelConfig{rate_limit_per_minute: per_minute} = config when is_integer(per_minute) ->
        {:limited, per_minute, config.rate_limit_burst || per_minute}

      _ ->
        :unlimited
    end
  end

  @spec create_channel_config(Tenant.t(), map()) ::
          {:ok, ChannelConfig.t()} | Errors.t(map())
  def create_channel_config(%Tenant{} = tenant, attrs) do
    tenant
    |> Ecto.build_assoc(:channel_configs)
    |> ChannelConfig.changeset(attrs)
    |> Repo.insert()
    |> Errors.handle_changeset_error()
  end

  @spec update_channel_config(ChannelConfig.t(), map()) ::
          {:ok, ChannelConfig.t()} | Errors.t(map())
  def update_channel_config(%ChannelConfig{} = channel_config, attrs) do
    channel_config
    |> ChannelConfig.changeset(attrs)
    |> Repo.update()
    |> Errors.handle_changeset_error()
  end

  @spec delete_channel_config(ChannelConfig.t()) ::
          {:ok, ChannelConfig.t()} | Errors.t(map())
  def delete_channel_config(%ChannelConfig{} = channel_config) do
    channel_config
    |> Repo.delete()
    |> Errors.handle_changeset_error()
  end

  @spec fetch_channel_config_by_inbound_token(String.t()) ::
          {:ok, ChannelConfig.t()} | {:error, :not_found}
  def fetch_channel_config_by_inbound_token(token) when is_binary(token) do
    hash = ChannelConfig.hash_token(token)

    ChannelConfig
    |> where([c], c.inbound_token_hash == ^hash and c.enabled == true)
    |> join(:inner, [c], t in assoc(c, :tenant), on: t.status == :active)
    |> preload([c, t], tenant: t)
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      channel_config -> {:ok, channel_config}
    end
  end

  def fetch_channel_config_by_inbound_token(_token), do: {:error, :not_found}

  @spec rotate_inbound_token(ChannelConfig.t()) ::
          {:ok, ChannelConfig.t()} | Errors.t(map())
  def rotate_inbound_token(%ChannelConfig{} = channel_config) do
    channel_config
    |> ChannelConfig.rotate_inbound_token_changeset()
    |> Repo.update()
    |> Errors.handle_changeset_error()
  end

  @spec list_provider_credentials() :: [ProviderCredential.t()]
  def list_provider_credentials do
    ProviderCredential
    |> order_by([p], asc: p.channel)
    |> Repo.all()
  end

  @spec get_provider_credential(binary()) ::
          {:ok, ProviderCredential.t()} | {:error, :not_found}
  def get_provider_credential(id) do
    case Repo.get(ProviderCredential, id) do
      nil -> {:error, :not_found}
      provider_credential -> {:ok, provider_credential}
    end
  end

  @spec fetch_active_provider(atom()) ::
          {:ok, ProviderCredential.t()} | {:error, :not_found}
  def fetch_active_provider(channel) do
    case Repo.get_by(ProviderCredential, channel: channel, status: :active) do
      nil -> {:error, :not_found}
      provider_credential -> {:ok, provider_credential}
    end
  end

  @spec create_provider_credential(map()) ::
          {:ok, ProviderCredential.t()} | Errors.t(map())
  def create_provider_credential(attrs) do
    %ProviderCredential{}
    |> ProviderCredential.changeset(attrs)
    |> Repo.insert()
    |> Errors.handle_changeset_error()
  end

  @spec update_provider_credential(ProviderCredential.t(), map()) ::
          {:ok, ProviderCredential.t()} | Errors.t(map())
  def update_provider_credential(%ProviderCredential{} = provider_credential, attrs) do
    provider_credential
    |> ProviderCredential.changeset(attrs)
    |> Repo.update()
    |> Errors.handle_changeset_error()
  end

  @spec disable_provider_credential(ProviderCredential.t()) ::
          {:ok, ProviderCredential.t()} | Errors.t(map())
  def disable_provider_credential(%ProviderCredential{} = provider_credential) do
    provider_credential
    |> ProviderCredential.changeset(%{status: :disabled})
    |> Repo.update()
    |> Errors.handle_changeset_error()
  end
end
