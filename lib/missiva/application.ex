defmodule Missiva.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        MissivaWeb.Telemetry,
        Missiva.Repo,
        Missiva.Vault,
        telemetry_ui_child(),
        {DNSCluster, query: Application.get_env(:missiva, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Missiva.PubSub},
        {Registry, keys: :unique, name: Missiva.Registry},
        {DynamicSupervisor, name: Missiva.DynamicSupervisor, strategy: :one_for_one},
        {Missiva.Messaging.RateLimiter, clean_period: :timer.minutes(10)},
        {Oban, Application.fetch_env!(:missiva, Oban)},
        MissivaWeb.Endpoint
      ]
      |> Enum.reject(&is_nil/1)

    opts = [strategy: :one_for_one, name: Missiva.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    MissivaWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp telemetry_ui_child do
    if Application.get_env(:missiva, :telemetry_ui_enabled, false) do
      {TelemetryUI, telemetry_ui_config()}
    end
  end

  defp telemetry_ui_config do
    [
      metrics: MissivaWeb.Telemetry.metrics(),
      theme: %{title: "Missiva Metrics"},
      backend: %TelemetryUI.Backend.EctoPostgres{repo: Missiva.Repo}
    ]
  end
end
