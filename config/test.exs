import Config

config :missiva, Missiva.Vault,
  ciphers: [
    default:
      {Cloak.Ciphers.AES.GCM,
       tag: "AES.GCM.V1", key: Base.decode64!("mhZ9gw14Ol1QYKfLtDcCK8/LFSB1F7npp6aAMrFv9Y4=")}
  ]

config :missiva, Missiva.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "missiva_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

config :missiva, MissivaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "EVEX4cfEOFNvRIZ20m+9b+NWkfb6vzDcAUukWY1TS6LEwuWcTLCDfu4wqcn1hZLs",
  server: false

config :missiva, Oban, testing: :manual

config :missiva, :webhook_req_options, plug: {Req.Test, Missiva.Webhooks}

config :missiva, :telegram_req_options, plug: {Req.Test, Missiva.Channels.Senders.Telegram}

config :logger, level: :warning

config :phoenix, :plug_init_mode, :runtime

config :phoenix,
  sort_verified_routes_query_params: true
