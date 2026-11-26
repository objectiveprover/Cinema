defmodule CinemaWeb.HealthTest do
  use CinemaWeb.ConnCase, async: true

  test "GET /healthz answers 200 without caching", %{conn: conn} do
    conn = get(conn, "/healthz")
    assert conn.status == 200
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert JSON.decode!(conn.resp_body) == %{"ok" => true}
  end
end
