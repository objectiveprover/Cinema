defmodule CinemaWeb.ConfigLiveTest do
  use CinemaWeb.ConnCase

  alias Cinema.{Import, Libraries, Paths, Repo}

  setup do
    File.rm_rf!(Paths.media_dir())
    Libraries.ensure_defaults()
    Cinema.Settings.load()
    :ok
  end

  test "each tab renders", %{conn: conn} do
    for {tab, text} <- [
          import: "Needs attention",
          libraries: "New library",
          settings: "Hardware encoding",
          status: "TMDB_TOKEN"
        ] do
      {:ok, _view, html} = live(conn, ~p"/config/#{tab}")
      assert html =~ text
    end
  end

  test "creating a library adds it to the list and the nav", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/config/libraries")

    html =
      view
      |> form("form[phx-submit=create_library]", library: %{name: "Anime", kind: "shows"})
      |> render_submit()

    assert html =~ "Created Anime."
    assert render(view) =~ ~s(href="/library/anime")
  end

  test "a release that needs a match shows its candidates", %{conn: conn} do
    movies = hd(Libraries.list())
    {:ok, item} = Import.enqueue_release(movies, "Heat.mkv", "fp")

    Repo.update!(
      Ecto.Changeset.change(item,
        status: "needs_match",
        message: "Some videos need to be matched by hand.",
        files: [
          %{
            "path" => "Heat.mkv",
            "status" => "unmatched",
            "reason" => "More than one movie could be “Heat”.",
            "guess" => %{"title" => "Heat"},
            "candidates" => [
              %{"tmdb_id" => 949, "title" => "Heat", "year" => 1995, "poster_path" => nil}
            ]
          }
        ]
      )
    )

    {:ok, view, html} = live(conn, ~p"/config/import")
    assert html =~ "More than one movie could be"
    assert html =~ "Use this"

    view |> element("button", "Use this") |> render_click()

    assert %{status: "waiting", manual: %{"Heat.mkv" => %{"tmdb_id" => 949}}} =
             Import.get!(item.id)
  end

  test "settings are saved", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/config/settings")
    html = view |> form("#settings", settings: %{trash_days: "9"}) |> render_submit()
    assert html =~ "Settings saved."
    assert Cinema.Settings.get(:trash_days) == 9
  end
end
