defmodule Missiva.ChannelsTest do
  use Missiva.DataCase, async: true

  alias Missiva.Channels
  alias Missiva.Channels.ChannelConfig
  alias Missiva.Channels.ProviderCredential

  describe "channel configs" do
    setup do
      %{tenant: insert(:tenant)}
    end

    test "create_channel_config/2 creates a config for the tenant", %{tenant: tenant} do
      assert {:ok, %ChannelConfig{} = config} =
               Channels.create_channel_config(tenant, %{
                 channel: :whatsapp,
                 rate_limit_per_minute: 30,
                 rate_limit_burst: 10
               })

      assert config.tenant_id == tenant.id
      assert config.channel == :whatsapp
      assert config.enabled
      assert config.rate_limit_per_minute == 30
      assert config.rate_limit_burst == 10
    end

    test "create_channel_config/2 rejects a duplicate channel for the same tenant", %{
      tenant: tenant
    } do
      {:ok, _} = Channels.create_channel_config(tenant, %{channel: :sms})

      assert {:error, :unprocessable_entity, errors} =
               Channels.create_channel_config(tenant, %{channel: :sms})

      assert errors[:channel]
    end

    test "create_channel_config/2 rejects a non-positive rate limit", %{tenant: tenant} do
      assert {:error, :unprocessable_entity, errors} =
               Channels.create_channel_config(tenant, %{channel: :sms, rate_limit_per_minute: 0})

      assert errors[:rate_limit_per_minute]
    end

    test "dispatch_limit/2 reports the configured limit, defaulting burst to the rate", %{
      tenant: tenant
    } do
      {:ok, _} =
        Channels.create_channel_config(tenant, %{channel: :sms, rate_limit_per_minute: 30})

      {:ok, _} =
        Channels.create_channel_config(tenant, %{
          channel: :whatsapp,
          rate_limit_per_minute: 100,
          rate_limit_burst: 10
        })

      assert Channels.dispatch_limit(tenant.id, :sms) == {:limited, 30, 30}
      assert Channels.dispatch_limit(tenant.id, :whatsapp) == {:limited, 100, 10}
    end

    test "dispatch_limit/2 is unlimited without a config or without a rate", %{tenant: tenant} do
      {:ok, _} = Channels.create_channel_config(tenant, %{channel: :sms})

      assert Channels.dispatch_limit(tenant.id, :sms) == :unlimited
      assert Channels.dispatch_limit(tenant.id, :telegram) == :unlimited
    end

    test "list/get/fetch are scoped to the tenant", %{tenant: tenant} do
      {:ok, config} = Channels.create_channel_config(tenant, %{channel: :email})
      other_tenant = insert(:tenant)
      _other = insert(:channel_config, tenant: other_tenant, channel: :email)

      assert [listed] = Channels.list_channel_configs(tenant)
      assert listed.id == config.id

      assert {:ok, _} = Channels.get_channel_config(tenant, config.id)
      assert {:error, :not_found} = Channels.get_channel_config(other_tenant, config.id)

      assert {:ok, found} = Channels.fetch_channel_config(tenant, :email)
      assert found.id == config.id
      assert {:error, :not_found} = Channels.fetch_channel_config(tenant, :sms)
    end

    test "update and delete", %{tenant: tenant} do
      {:ok, config} = Channels.create_channel_config(tenant, %{channel: :sms})

      assert {:ok, updated} = Channels.update_channel_config(config, %{enabled: false})
      refute updated.enabled

      assert {:ok, _} = Channels.delete_channel_config(updated)
      assert {:error, :not_found} = Channels.get_channel_config(tenant, config.id)
    end
  end

  describe "inbound tokens" do
    test "create_channel_config/2 generates an inbound token shown once" do
      {:ok, config} = Channels.create_channel_config(insert(:tenant), %{channel: :sms})

      assert "whin_" <> _ = config.inbound_token
      assert config.inbound_token_hash == ChannelConfig.hash_token(config.inbound_token)
      assert config.inbound_token_prefix == String.slice(config.inbound_token, 0, 13)
    end

    test "fetch_channel_config_by_inbound_token/1 resolves an enabled config of an active tenant" do
      {:ok, config} = Channels.create_channel_config(insert(:tenant), %{channel: :sms})

      assert {:ok, found} = Channels.fetch_channel_config_by_inbound_token(config.inbound_token)
      assert found.id == config.id
      assert found.tenant.id == config.tenant_id
    end

    test "fetch_channel_config_by_inbound_token/1 rejects unknown, disabled, or suspended" do
      assert {:error, :not_found} = Channels.fetch_channel_config_by_inbound_token("whin_nope")

      {:ok, disabled} = Channels.create_channel_config(insert(:tenant), %{channel: :sms})
      {:ok, _} = Channels.update_channel_config(disabled, %{enabled: false})

      assert {:error, :not_found} =
               Channels.fetch_channel_config_by_inbound_token(disabled.inbound_token)

      suspended = insert(:tenant, status: :suspended)
      config = insert(:channel_config, tenant: suspended)

      assert {:error, :not_found} =
               Channels.fetch_channel_config_by_inbound_token(config.inbound_token)
    end

    test "rotate_inbound_token/1 issues a new token and invalidates the old" do
      {:ok, config} = Channels.create_channel_config(insert(:tenant), %{channel: :sms})
      old = config.inbound_token

      assert {:ok, rotated} = Channels.rotate_inbound_token(config)
      assert rotated.inbound_token != old
      assert {:error, :not_found} = Channels.fetch_channel_config_by_inbound_token(old)
      assert {:ok, _} = Channels.fetch_channel_config_by_inbound_token(rotated.inbound_token)
    end
  end

  describe "provider credentials" do
    test "create_provider_credential/1 stores credentials encrypted and reads them back" do
      assert {:ok, %ProviderCredential{} = cred} =
               Channels.create_provider_credential(%{
                 channel: :whatsapp,
                 name: "Meta main",
                 credentials: %{"token" => "SECRET"}
               })

      reloaded = Repo.get!(ProviderCredential, cred.id)
      assert reloaded.credentials == %{"token" => "SECRET"}

      [[raw]] =
        Repo.query!(
          "SELECT credentials FROM provider_credentials WHERE id = $1",
          [Ecto.UUID.dump!(cred.id)]
        ).rows

      refute String.contains?(raw, "SECRET")
    end

    test "create_provider_credential/1 requires channel, name, and credentials" do
      assert {:error, :unprocessable_entity, errors} = Channels.create_provider_credential(%{})
      assert errors[:channel]
      assert errors[:name]
      assert errors[:credentials]
    end

    test "allows only one active credential per channel" do
      {:ok, _} =
        Channels.create_provider_credential(%{
          channel: :sms,
          name: "first",
          credentials: %{"k" => "v"}
        })

      assert {:error, :unprocessable_entity, errors} =
               Channels.create_provider_credential(%{
                 channel: :sms,
                 name: "second",
                 credentials: %{"k" => "v"}
               })

      assert errors[:channel]
    end

    test "allows a new active credential once the previous is disabled" do
      {:ok, first} =
        Channels.create_provider_credential(%{
          channel: :sms,
          name: "old",
          credentials: %{"k" => "v"}
        })

      {:ok, _} = Channels.disable_provider_credential(first)

      assert {:ok, _second} =
               Channels.create_provider_credential(%{
                 channel: :sms,
                 name: "new",
                 credentials: %{"k" => "v"}
               })
    end

    test "fetch_active_provider/1 returns the active credential and ignores disabled ones" do
      {:ok, active} =
        Channels.create_provider_credential(%{
          channel: :telegram,
          name: "bot",
          credentials: %{"k" => "v"}
        })

      assert {:ok, found} = Channels.fetch_active_provider(:telegram)
      assert found.id == active.id

      {:ok, _} = Channels.disable_provider_credential(active)
      assert {:error, :not_found} = Channels.fetch_active_provider(:telegram)
    end
  end
end
