import Config

config :missiva, Missiva.Vault,
  ciphers: [
    default:
      {Cloak.Ciphers.AES.GCM,
       tag: "AES.GCM.V1", key: Base.decode64!("LYvWPmWrxnpO9kKTwzpqumQ+tva3j9KyVRcVkxphkF0=")}
  ]

config :missiva, Missiva.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "missiva_dev",
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

config :missiva, MissivaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "kkSsaLR2kZRrxV2xp0d7HHWxF/3Zk+ex0LtCGCSGu1LG8JWf+9rdajnx3Xm/kLZP",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:missiva, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:missiva, ~w(--watch)]}
  ]

config :missiva, dev_routes: true

config :missiva, :channel_senders, %{telegram: Missiva.Channels.Senders.Telegram}
config :missiva, :channel_adapters, %{telegram: Missiva.Channels.Adapters.Telegram}
config :missiva, :telegram_req_options, plug: MissivaWeb.Dev.TelegramFake

config :logger, :default_formatter, format: "[$level] $message\n"

config :phoenix, :stacktrace_depth, 20
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  debug_heex_annotations: true,
  enable_expensive_runtime_checks: true
