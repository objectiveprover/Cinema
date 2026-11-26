defmodule CinemaWeb.Health do
  @moduledoc """
  `GET /healthz`: 200 while the server is up. ServiceMan polls it every few
  seconds, so it does no work and sits before request logging.
  """
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: method, path_info: ["healthz"]} = conn, _opts)
      when method in ["GET", "HEAD"] do
    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(200, ~s({"ok":true}))
    |> halt()
  end

  def call(conn, _opts), do: conn
end
