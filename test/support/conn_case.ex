defmodule CinemaWeb.ConnCase do
  @moduledoc "Tests of HTTP requests and LiveViews."
  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint CinemaWeb.Endpoint
      use CinemaWeb, :verified_routes
      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
    end
  end

  setup tags do
    Cinema.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
