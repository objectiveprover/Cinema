defmodule CinemaWeb.ProgressController do
  @moduledoc "`POST /progress`: the player's last position, sent as the tab closes."
  use CinemaWeb, :controller

  def create(conn, params) do
    case CinemaWeb.PlayerComponents.record(params) do
      :error -> send_resp(conn, 400, "")
      _ -> send_resp(conn, 204, "")
    end
  end
end
