import Config

# Everything host-specific (port, Media root, secrets) is resolved when the
# application starts, from ~/.config/cinema/config.json and the environment
# systemd passes in (see Cinema.Application). `serve` sets PHX_SERVER.
if System.get_env("PHX_SERVER") do
  config :cinema, CinemaWeb.Endpoint, server: true
end
