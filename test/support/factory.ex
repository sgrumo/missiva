defmodule Missiva.Factory do
  use ExMachina.Ecto, repo: Missiva.Repo

  alias Missiva.Accounts.Admin
  alias Missiva.Accounts.ApiKey
  alias Missiva.Accounts.Operator
  alias Missiva.Accounts.Tenant
  alias Missiva.Channels.ChannelConfig
  alias Missiva.Channels.ProviderCredential
  alias Missiva.Messaging.DeliveryEvent
  alias Missiva.Messaging.Message
  alias Missiva.Webhooks.Webhook

  @default_password "factory-password-123"

  @spec valid_password() :: String.t()
  def valid_password, do: @default_password

  @spec tenant_factory() :: Tenant.t()
  def tenant_factory do
    %Tenant{
      name: sequence(:tenant_name, &"Tenant #{&1}"),
      status: :active
    }
  end

  @spec operator_factory() :: Operator.t()
  def operator_factory do
    %Operator{
      email: sequence(:operator_email, &"operator#{&1}@example.com"),
      hashed_password: Argon2.hash_pwd_salt(@default_password),
      status: :active,
      tenant: build(:tenant)
    }
  end

  @spec admin_factory() :: Admin.t()
  def admin_factory do
    %Admin{
      email: sequence(:admin_email, &"admin#{&1}@example.com"),
      hashed_password: Argon2.hash_pwd_salt(@default_password)
    }
  end

  @spec api_key_factory() :: ApiKey.t()
  def api_key_factory do
    token = "mva_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    %ApiKey{
      name: sequence(:api_key_name, &"Key #{&1}"),
      token: token,
      key_hash: ApiKey.hash_token(token),
      key_prefix: String.slice(token, 0, 12),
      status: :active,
      tenant: build(:tenant)
    }
  end

  @spec channel_config_factory() :: ChannelConfig.t()
  def channel_config_factory do
    token = "whin_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    %ChannelConfig{
      channel: :sms,
      enabled: true,
      rate_limit_per_minute: 60,
      rate_limit_burst: 60,
      settings: %{},
      inbound_token: token,
      inbound_token_hash: ChannelConfig.hash_token(token),
      inbound_token_prefix: String.slice(token, 0, 13),
      tenant: build(:tenant)
    }
  end

  @spec provider_credential_factory() :: ProviderCredential.t()
  def provider_credential_factory do
    %ProviderCredential{
      channel: :sms,
      name: sequence(:provider_name, &"Provider #{&1}"),
      credentials: %{"api_key" => "secret-#{System.unique_integer([:positive])}"},
      status: :active
    }
  end

  @spec message_factory() :: Message.t()
  def message_factory do
    %Message{
      channel: :sms,
      status: :queued,
      masked_recipient: "+39••••••12",
      tenant: build(:tenant)
    }
  end

  @spec delivery_event_factory() :: DeliveryEvent.t()
  def delivery_event_factory do
    %DeliveryEvent{
      status: :queued,
      occurred_at: DateTime.truncate(DateTime.utc_now(), :second),
      message: build(:message)
    }
  end

  @spec webhook_factory() :: Webhook.t()
  def webhook_factory do
    %Webhook{
      type: :inbound,
      url: sequence(:webhook_url, &"https://example.com/hooks/#{&1}"),
      secret: "whsec_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false),
      enabled: true,
      tenant: build(:tenant)
    }
  end
end
