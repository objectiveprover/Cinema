defmodule CinemaWeb.PagesTest do
  use CinemaWeb.ConnCase

  import Cinema.LibraryFixtures
  alias Cinema.{Catalog, Progress, Repo}
  alias Cinema.Catalog.{Movie, Show}

  setup_all do
    ensure_clips()
  end

  setup do
    fresh_media()
    :ok
  end

  test "an empty Home says where to put files", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "Inbox/Movies"
  end

  describe "with a library" do
    setup do
      imported!("Movies", "Alien.1979.mkv")
      imported!("Movies", "Heat.1995.mkv")
      drop("TV Shows", [{"Dark/Dark.S01E01.mkv", :video}, {"Dark/Dark.S01E02.mkv", :video}])
      %{status: "done"} = import!("TV Shows", "Dark")
      %{alien: Repo.get_by!(Movie, tmdb_id: 348), dark: Repo.get_by!(Show, tmdb_id: 70_523)}
    end

    test "Home: continue watching, movies to watch, then each library", %{
      conn: conn,
      dark: dark,
      alien: alien
    } do
      Progress.record("episode", Catalog.episode(dark.id, 1, 1).id, 120.0, 3000.0)
      Progress.record("movie", alien.id, 300.0, 6000.0)

      {:ok, _view, html} = live(conn, ~p"/")
      assert html =~ "Continue watching"
      assert html =~ ~s(href="/shows/#{dark.id}/s/1/e/1")
      assert html =~ "Movies to watch"
      assert html =~ ~s(href="/library/movies")
      assert html =~ ~s(href="/library/tv-shows")

      # The movie being watched is the first in Movies to watch.
      [_, to_watch | _] = String.split(html, "Movies to watch")
      assert to_watch |> String.split("tile__title") |> Enum.at(1) =~ "Alien"
    end

    test "a library page filters through the URL", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/library/movies")
      assert html =~ "Alien" and html =~ "Heat"

      view |> form("form.filters", %{"q" => "hea"}) |> render_change()
      assert_patch(view, ~p"/library/movies?q=hea")
      html = render(view)
      assert html =~ "Heat"
      refute html =~ ">Alien<"
    end

    test "a movie page shows the movie and marks it watched", %{conn: conn, alien: alien} do
      {:ok, view, html} = live(conn, ~p"/movies/#{alien.id}")
      assert html =~ "Alien"
      assert html =~ ~s(class="masthead__year">1979<)
      assert html =~ "Director 348"
      assert html =~ "Imported as Alien.1979.mkv"

      view |> element("button", "Mark watched") |> render_click()
      assert %{finished: true} = Progress.get("movie", alien.id)
      assert render(view) =~ "Mark unwatched"
    end

    test "a show opens on the next episode and lists them all", %{conn: conn, dark: dark} do
      assert {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/shows/#{dark.id}")
      assert to == ~p"/shows/#{dark.id}/s/1/e/1"
      {:ok, view, _html} = live(conn, to)

      html = render(view)
      assert html =~ "S01E01"
      assert html =~ "Title 1x3", "episodes without a file are listed too"
      assert html =~ "episode--missing"

      view |> element(~s(a[href="/shows/#{dark.id}/s/1/e/2"])) |> render_click()
      assert render(view) =~ "S01E02"
    end

    test "marking a season watched moves the show on", %{conn: conn, dark: dark} do
      {:ok, view, _} = live(conn, ~p"/shows/#{dark.id}/s/1/e/1")
      view |> element("#season-1 button", "Mark season watched") |> render_click()
      assert Progress.get("episode", Catalog.episode(dark.id, 1, 2).id).finished
    end

    test "a show's Edit popup sets its type; an anthology names its seasons",
         %{conn: conn, dark: dark} do
      season = Repo.get_by!(Cinema.Catalog.Season, show_id: dark.id, season_number: 1)
      Repo.update!(Ecto.Changeset.change(season, name: "Origins"))

      {:ok, view, html} = live(conn, ~p"/shows/#{dark.id}/s/1/e/1")
      refute html =~ "Anthology"
      refute html =~ "Fix match"
      assert html =~ "Season 1</h2>"

      html = view |> element("button", "Edit") |> render_click()
      assert html =~ ~s(id="show-edit")
      assert html =~ "Refresh from TMDB"
      assert html =~ "Move to the trash"

      view |> form("#show-kind-form", %{kind: "anthology"}) |> render_change()
      assert Repo.reload!(dark).kind == "anthology"
      assert has_element?(view, "#show-kind-form option[selected]", "Anthology")

      html = render(view)
      assert html =~ "Anthology"
      assert html =~ "Season 1: Origins"

      # Fixing the match happens in the same popup.
      html = view |> element("#show-edit button", "Choose another title") |> render_click()
      assert html =~ ~s(id="show-fix")
      assert has_element?(view, "#fix-match form")
    end

    test "an extra's Edit matches it with a missing episode", %{conn: conn, dark: dark} do
      drop("TV Shows", [
        {"Dark More/Dark.S01E03.mkv", :video},
        {"Dark More/Featurettes/Making Of.mkv", :video}
      ])

      %{status: "done"} = import!("TV Shows", "Dark More")
      {:ok, view, _} = live(conn, ~p"/shows/#{dark.id}/s/1/e/1")

      html = view |> element("button[phx-click=edit_extra]", "Edit") |> render_click()
      assert html =~ ~s(id="extra-edit")
      assert html =~ "Match with a missing episode"

      # Only episodes without a video, Specials first.
      choices = view |> element("#extra-match-form") |> render()
      assert choices =~ "Specials"
      assert choices =~ "S00E01"
      assert choices =~ "S02E02"
      refute choices =~ "S01E01"
      assert :binary.match(choices, "S00E01") < :binary.match(choices, "S02E01")

      special = Catalog.episode(dark.id, 0, 1)
      html = view |> form("#extra-match-form", %{episode: special.id}) |> render_submit()

      assert html =~ "Making Of is now S00E01"
      refute html =~ ~s(id="extra-edit")
      assert Catalog.show_extras(dark) == []
      assert [_] = Repo.preload(special, :files, force: true).files
    end

    test "fix match from a movie page", %{conn: conn} do
      heat = Repo.get_by!(Movie, tmdb_id: 949)
      {:ok, view, _} = live(conn, ~p"/movies/#{heat.id}")
      view |> element("button", "Fix match") |> render_click()
      view |> form("#fix-match form", %{"query" => "Heat", "year" => "1972"}) |> render_submit()
      view |> element("#fix-match button", "Use this") |> render_click()

      new = Repo.get_by!(Movie, tmdb_id: 11_111)
      assert_redirect(view, ~p"/movies/#{new.id}")
    end

    test "Subtitles lists the video's tracks and searches", %{conn: conn, alien: alien} do
      {:ok, view, _} = live(conn, ~p"/movies/#{alien.id}")
      html = view |> element("button", "Subtitles") |> render_click()
      assert html =~ "OpenSubtitles"
      assert html =~ "no text subtitles yet"
    end

    test "the trash tab lists removed titles and moves them back", %{conn: conn, alien: alien} do
      Cinema.Catalog.Manage.remove_title(alien)
      {:ok, view, html} = live(conn, ~p"/config/trash")
      assert html =~ "Alien (1979) {tmdb-348}/Alien (1979).mkv"

      html = view |> element("button", "Move back to the inbox") |> render_click()
      assert html =~ "imported again"
      assert html =~ "Empty."
    end

    test "unknown titles go back Home", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/movies/999999")
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/shows/nope")
    end
  end
end
