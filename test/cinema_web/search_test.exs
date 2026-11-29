defmodule CinemaWeb.SearchTest do
  use CinemaWeb.ConnCase

  import Cinema.LibraryFixtures
  alias Cinema.{Import, Repo}
  alias Cinema.Catalog.Movie

  setup_all do
    ensure_clips()
  end

  setup do
    fresh_media()
    :ok
  end

  test "a movie in a TV library's inbox is found as a movie and moved to Movies", %{conn: conn} do
    drop("TV Shows", [{"Alien (1979)/Alien.mkv", :video}])
    item = import!("TV Shows", "Alien (1979)")

    {:ok, view, html} = live(conn, ~p"/config/import")
    assert html =~ "Search TMDB shows"

    html =
      view
      |> form("form[phx-submit=search_series]", %{"query" => "Alien", "year" => ""})
      |> render_submit()

    assert html =~ "No show on TMDB is called “Alien”"
    refute html =~ "Nothing found."

    html = view |> element("button[phx-click=move_library]", "Move to Movies") |> render_click()
    assert html =~ "Moved to Movies; importing it there."

    assert %{status: "discarded"} = Import.get!(item.id)
    [moved] = Import.active()
    assert moved.library.name == "Movies"

    assert %{status: "done"} = Cinema.Import.Run.run(moved)
    assert Repo.get_by(Movie, tmdb_id: 348)
  end

  test "a movie that matches better than any show found is offered too", %{conn: conn} do
    drop("TV Shows", [{"Alien (1979)/Alien.mkv", :video}])
    import!("TV Shows", "Alien (1979)")

    # TMDB's TV search finds a show that only starts with the words.
    Req.Test.stub(Cinema.Metadata.TMDB, fn
      %{request_path: "/3/search/tv"} = conn ->
        Req.Test.json(conn, %{
          "results" => [%{"id" => 1, "name" => "Alien Nation", "first_air_date" => "1989-09-18"}]
        })

      conn ->
        Cinema.FakeTMDB.call(conn)
    end)

    {:ok, view, _} = live(conn, ~p"/config/import")

    html =
      view
      |> form("form[phx-submit=search_series]", %{"query" => "Alien", "year" => ""})
      |> render_submit()

    assert has_element?(view, "button[phx-click=choose_series_show]", "Use this")
    assert html =~ "A movie, Alien (1979), matches “Alien” better than these shows"
    assert has_element?(view, "button[phx-click=move_library]", "Move to Movies")

    # A show named exactly as typed isn't second-guessed.
    view
    |> form("form[phx-submit=search_series]", %{"query" => "Alien Nation", "year" => ""})
    |> render_submit()

    refute has_element?(view, "button[phx-click=move_library]")
  end

  test "a TV search that finds nothing, and no movie either, says so", %{conn: conn} do
    drop("TV Shows", [{"Nowhere (1999)/Nowhere.mkv", :video}])
    import!("TV Shows", "Nowhere (1999)")

    {:ok, view, _} = live(conn, ~p"/config/import")

    html =
      view
      |> form("form[phx-submit=search_series]", %{"query" => "Nowhere", "year" => ""})
      |> render_submit()

    assert html =~ "Nothing found."
    refute has_element?(view, "button[phx-click=move_library]")
  end

  test "a season's Find on TMDB says when TMDB can't be asked", %{conn: conn} do
    terror = "The Terror (2018) {tmdb-75191}"
    drop("TV Shows", [{"#{terror}/The.Terror.S03E01.mkv", :video}])
    assert %{status: "needs_match"} = import!("TV Shows", terror)

    {:ok, view, _} = live(conn, ~p"/config/import")
    Req.Test.stub(Cinema.Metadata.TMDB, &Plug.Conn.send_resp(&1, 401, "{}"))
    html = view |> element("button[phx-click=open_season_edit]", "Edit") |> render_click()

    assert html =~ "TMDB refused the token"
    refute html =~ "Nothing found."
  end

  test "fix match clears an error once a search works again", %{conn: conn} do
    imported!("Movies", "Heat.1995.mkv")
    heat = Repo.get_by!(Movie, tmdb_id: 949)
    {:ok, view, _} = live(conn, ~p"/movies/#{heat.id}")
    view |> element("button", "Fix match") |> render_click()

    Req.Test.stub(Cinema.Metadata.TMDB, &Plug.Conn.send_resp(&1, 401, "{}"))
    html = view |> form("#fix-match form", %{"query" => "Heat", "year" => ""}) |> render_submit()
    assert html =~ "TMDB refused the token"

    Req.Test.stub(Cinema.Metadata.TMDB, &Cinema.FakeTMDB.call/1)
    html = view |> form("#fix-match form", %{"query" => "Heat", "year" => ""}) |> render_submit()
    refute html =~ "TMDB refused the token"
    assert has_element?(view, "#fix-match button", "Use this")
  end
end
