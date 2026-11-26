import Config

config :cinema, CinemaWeb.Endpoint,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "RARuYz5LJTf089hkpFBZ+mFUPB1yERVVIDPWPxNwuBZCENM1bmTx4sLO6i+Lal94",
  watchers: [
    esbuild_js: {Esbuild, :install_and_run, [:cinema_js, ~w(--sourcemap=inline --watch)]},
    esbuild_css: {Esbuild, :install_and_run, [:cinema_css, ~w(--watch)]}
  ],
  live_reload: [
    web_console_logger: true,
    patterns: [
      ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg|woff2)$"E,
      ~r"lib/cinema_web/router\.ex$"E,
      ~r"lib/cinema_web/(controllers|live|components)/.*\.(ex|heex)$"E
    ]
  ]

config :logger, :default_formatter, format: "[$level] $message\n"
config :phoenix, :stacktrace_depth, 20
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  debug_heex_annotations: true,
  debug_attributes: true,
  enable_expensive_runtime_checks: true

# CINEMA_FAKE_TMDB=1 answers TMDB requests from a small fixed catalogue
# (dev/fake_tmdb.ex), to try imports without a token.
if System.get_env("CINEMA_FAKE_TMDB") do
  config :cinema, Cinema.Metadata.TMDB,
    token: "fake",
    req: [plug: &Cinema.FakeTMDB.call/1, retry: false]
end
