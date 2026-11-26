import Config

# Tests never read ~/.config/cinema: they get a Media root under tmp/.
config :cinema, :config_file, :none
config :cinema, :media_dir, Path.expand("../tmp/test/media", __DIR__)

config :cinema, Cinema.Repo,
  database: Path.expand("../tmp/test/cinema.db", __DIR__),
  pool: Ecto.Adapters.SQL.Sandbox

config :cinema, Cinema.MetaRepo,
  database: Path.expand("../tmp/test/metadata.db", __DIR__),
  pool: Ecto.Adapters.SQL.Sandbox

config :cinema, Oban, testing: :manual
config :cinema, :boot, false

config :cinema, Cinema.Metadata.OpenSubtitles,
  api_key: "test-key",
  username: "someone",
  password: "secret",
  req: [plug: {Req.Test, Cinema.Metadata.OpenSubtitles}, retry: false]

config :cinema, Cinema.Metadata.TMDB,
  token: "test-token",
  req: [plug: {Req.Test, Cinema.Metadata.TMDB}, retry: false]

config :cinema, CinemaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "rx+J0OfcIP2dysXxAI9Juh6sw1GlIqdR4lbw82DO5Tni5pX7BR2eXqqPvoxCnAXJ",
  server: false

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime
config :phoenix_live_view, enable_expensive_runtime_checks: true
config :phoenix, sort_verified_routes_query_params: true
