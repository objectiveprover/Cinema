import Config

config :cinema,
  ecto_repos: [Cinema.Repo, Cinema.MetaRepo],
  generators: [timestamp_type: :utc_datetime]

config :cinema, CinemaWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [formats: [html: CinemaWeb.ErrorHTML, json: CinemaWeb.ErrorJSON], layout: false],
  pubsub_server: Cinema.PubSub,
  live_view: [signing_salt: "Aiv6TNuK"],
  # Only reachable through Caddy on the LAN (see README), so any origin is fine.
  check_origin: false

# Transactions take the write lock when they start (IMMEDIATE): a transaction
# that only later tries to write would fail at once with "Database busy" if
# another connection is writing, instead of waiting for busy_timeout.
sqlite = [
  pool_size: 5,
  journal_mode: :wal,
  busy_timeout: 10_000,
  default_transaction_mode: :immediate
]

config :cinema, Cinema.Repo, sqlite
config :cinema, Cinema.MetaRepo, sqlite

config :cinema, Oban,
  engine: Oban.Engines.Lite,
  notifier: Oban.Notifiers.PG,
  repo: Cinema.Repo,
  queues: [import: 1, metadata: 1, images: 3],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 3600},
    {Oban.Plugins.Cron, crontab: [{"17 * * * *", Cinema.Housekeeping}]}
  ]

config :phoenix_live_view, root_tag_attribute: "phx-r"

config :esbuild,
  version: "0.25.4",
  cinema_js: [
    args: ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ],
  cinema_css: [
    args: ~w(css/app.css --bundle --outdir=../priv/static/assets/css --external:/fonts/*),
    cd: Path.expand("../assets", __DIR__)
  ]

config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix, :json_library, JSON
config :ecto_sqlite3, json_library: JSON

import_config "#{config_env()}.exs"
