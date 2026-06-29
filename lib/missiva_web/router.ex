defmodule MissivaWeb.Router do
  use MissivaWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {MissivaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :authenticated do
    plug MissivaWeb.Plugs.Auth
  end

  # Health & Metrics
  forward("/health", MissivaWeb.Health.Router)

  # Public API
  scope "/api", MissivaWeb do
    pipe_through :api

    post "/webhooks/:token", WebhookController, :ingest
  end

  # Authenticated API
  scope "/api", MissivaWeb do
    pipe_through [:api, :authenticated]

    post "/messages", MessageController, :create
    get "/messages/:id", MessageController, :show
  end

  # Admin (browser + LiveView)
  scope "/admin", MissivaWeb do
    pipe_through :browser

    live_session :admin, on_mount: [MissivaWeb.Live.AuthHook] do
      # Admin LiveViews go here
    end
  end

  # Metrics dashboard (telemetry_ui)
  if Application.compile_env(:missiva, :dev_routes) do
    scope "/dev", MissivaWeb do
      pipe_through :browser

      live "/playground", DevPlaygroundLive
    end

    scope "/dev", MissivaWeb do
      pipe_through :api

      post "/sink/:token", DevSinkController, :receive
    end
  end
end
