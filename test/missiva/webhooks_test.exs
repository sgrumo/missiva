defmodule Missiva.WebhooksTest do
  use Missiva.DataCase, async: true

  alias Missiva.Webhooks
  alias Missiva.Webhooks.Webhook

  setup do
    %{tenant: insert(:tenant)}
  end

  describe "create_webhook/2" do
    test "creates a webhook and auto-generates an encrypted secret", %{tenant: tenant} do
      assert {:ok, %Webhook{} = webhook} =
               Webhooks.create_webhook(tenant, %{type: :inbound, url: "https://acme.test/hook"})

      assert webhook.tenant_id == tenant.id
      assert webhook.type == :inbound
      assert webhook.enabled
      assert String.starts_with?(webhook.secret, "whsec_")

      reloaded = Repo.get!(Webhook, webhook.id)
      assert reloaded.secret == webhook.secret

      [[raw]] =
        Repo.query!(
          "SELECT secret FROM webhooks WHERE id = $1",
          [Ecto.UUID.dump!(webhook.id)]
        ).rows

      refute String.contains?(raw, "whsec_")
    end

    test "rejects an invalid url", %{tenant: tenant} do
      assert {:error, :unprocessable_entity, errors} =
               Webhooks.create_webhook(tenant, %{type: :inbound, url: "not-a-url"})

      assert errors[:url]
    end

    test "rejects a second webhook of the same type for the tenant", %{tenant: tenant} do
      {:ok, _} = Webhooks.create_webhook(tenant, %{type: :inbound, url: "https://acme.test/a"})

      assert {:error, :unprocessable_entity, errors} =
               Webhooks.create_webhook(tenant, %{type: :inbound, url: "https://acme.test/b"})

      assert errors[:type]
    end
  end

  describe "update, rotate, delete" do
    test "update_webhook/2 changes url and enablement but keeps the secret", %{tenant: tenant} do
      {:ok, webhook} =
        Webhooks.create_webhook(tenant, %{type: :inbound, url: "https://acme.test/hook"})

      assert {:ok, updated} =
               Webhooks.update_webhook(webhook, %{url: "https://acme.test/new", enabled: false})

      assert updated.url == "https://acme.test/new"
      refute updated.enabled
      assert updated.secret == webhook.secret
    end

    test "rotate_secret/1 replaces the secret", %{tenant: tenant} do
      {:ok, webhook} =
        Webhooks.create_webhook(tenant, %{type: :inbound, url: "https://acme.test/hook"})

      assert {:ok, rotated} = Webhooks.rotate_secret(webhook)
      refute rotated.secret == webhook.secret
      assert String.starts_with?(rotated.secret, "whsec_")
    end

    test "delete_webhook/1 removes it", %{tenant: tenant} do
      {:ok, webhook} =
        Webhooks.create_webhook(tenant, %{type: :inbound, url: "https://acme.test/hook"})

      assert {:ok, _} = Webhooks.delete_webhook(webhook)
      assert {:error, :not_found} = Webhooks.get_webhook(tenant, webhook.id)
    end
  end

  describe "lookups" do
    test "list/get/fetch are scoped to the tenant", %{tenant: tenant} do
      {:ok, webhook} =
        Webhooks.create_webhook(tenant, %{type: :inbound, url: "https://acme.test/hook"})

      other_tenant = insert(:tenant)
      _other = insert(:webhook, tenant: other_tenant)

      assert [listed] = Webhooks.list_webhooks(tenant)
      assert listed.id == webhook.id

      assert {:ok, _} = Webhooks.get_webhook(tenant, webhook.id)
      assert {:error, :not_found} = Webhooks.get_webhook(other_tenant, webhook.id)

      assert {:ok, found} = Webhooks.fetch_webhook(tenant, :inbound)
      assert found.id == webhook.id
    end
  end
end
