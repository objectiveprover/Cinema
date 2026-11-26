defmodule CinemaWeb.PlayerTest do
  use CinemaWeb.ConnCase

  import Cinema.LibraryFixtures
  alias Cinema.{Catalog, Progress, Repo}
  alias Cinema.Catalog.{Movie, Show}

  setup_all do
    ensure_clips()
  end

  setup do
    fresh_media()
    imported!("Movies", "Alien.1979.mkv")

    drop("TV Shows", [
      {"Dark/Dark.S01E01.mkv", :video},
      {"Dark/Dark.S01E02E03.mkv", :video},
      {"Dark/Dark.S02E01.mkv", :video}
    ])

    %{status: "done"} = import!("TV Shows", "Dark")
    %{alien: Repo.get_by!(Movie, tmdb_id: 348), dark: Repo.get_by!(Show, tmdb_id: 70_523)}
  end

  test "a movie's player streams its file and resumes where it was left", %{
    conn: conn,
    alien: alien
  } do
    Progress.record("movie", alien.id, 600.0, 6000.0)
    {:ok, view, _} = live(conn, ~p"/movies/#{alien.id}")
    html = render(view)

    file = Catalog.movie_files(alien).versions |> hd()
    assert html =~ ~r|data-src="/stream/#{file.id}/[A-Za-z0-9_-]{16}/master.m3u8"|
    assert html =~ ~s(data-start="600.0")
    assert html =~ ~s(data-item="movie:#{alien.id}")

    render_hook(view, "progress", %{
      "item" => "movie:#{alien.id}",
      "position" => 900.0,
      "duration" => 6000.0,
      "ended" => false
    })

    assert %{position: 900.0} = Progress.get("movie", alien.id)
  end

  test "the end of an episode counts it watched and counts down to the next", %{
    conn: conn,
    dark: dark
  } do
    e1 = Catalog.episode(dark.id, 1, 1)
    {:ok, view, _} = live(conn, ~p"/shows/#{dark.id}/s/1/e/1")

    render_hook(view, "progress", %{
      "item" => "episode:#{e1.id}",
      "position" => 3000.0,
      "duration" => 3000.0,
      "ended" => true
    })

    assert Progress.get("episode", e1.id).finished

    html = render(view)
    assert html =~ "Up next"
    assert html =~ "S01E02"

    view |> element("button", "Play now") |> render_click()
    assert_patch(view, ~p"/shows/#{dark.id}/s/1/e/2?autoplay=1")
    assert_push_event(view, "player:load", %{autoplay: true, item: "episode:" <> _})
  end

  test "a file with two episodes counts for both, and next skips to another file", %{
    conn: conn,
    dark: dark
  } do
    e2 = Catalog.episode(dark.id, 1, 2)
    e3 = Catalog.episode(dark.id, 1, 3)
    {:ok, view, _} = live(conn, ~p"/shows/#{dark.id}/s/1/e/2")
    assert render(view) =~ "S01E02–E03"

    render_hook(view, "progress", %{
      "item" => "episode:#{e2.id}",
      "position" => 10.0,
      "duration" => 10.0,
      "ended" => true
    })

    assert Progress.get("episode", e2.id).finished
    assert Progress.get("episode", e3.id).finished
    assert render(view) =~ "S02E01"
  end

  test "the countdown can be cancelled", %{conn: conn, dark: dark} do
    e1 = Catalog.episode(dark.id, 1, 1)
    {:ok, view, _} = live(conn, ~p"/shows/#{dark.id}/s/1/e/1")

    render_hook(view, "progress", %{
      "item" => "episode:#{e1.id}",
      "position" => 50.0,
      "duration" => 50.0,
      "ended" => true
    })

    view |> element("button", "Cancel") |> render_click()
    refute render(view) =~ "Up next"
  end

  test "the beacon records the last position", %{conn: conn, alien: alien} do
    conn =
      post(conn, "/progress", %{
        "item" => "movie:#{alien.id}",
        "position" => 1234.5,
        "duration" => 6000.0
      })

    assert conn.status == 204
    assert %{position: 1234.5} = Progress.get("movie", alien.id)

    assert post(build_conn(), "/progress", %{"item" => "nonsense"}).status == 400
  end
end
