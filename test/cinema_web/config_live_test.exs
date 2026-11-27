defmodule CinemaWeb.ConfigLiveTest do
  use CinemaWeb.ConnCase

  alias Cinema.{Import, Libraries, Paths, Repo}
  import Cinema.LibraryFixtures, only: [ensure_clips: 0, fresh_media: 0, imported!: 2, library: 1]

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

  test "the status tab says who transcodes and who does what", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/config/status")
    [{_, using} | _] = transcoding = status_transcoding()
    assert html =~ using

    for {who, work} <- tl(transcoding), do: assert(html =~ who and html =~ work)
  end

  defp status_transcoding do
    encoder = Cinema.Stream.Encoder.current()
    label = %{vaapi: "VAAPI", qsv: "Quick Sync", software: "CPU (libx264)"}[encoder]
    [{"Transcoding with", label} | Cinema.Stream.Encoder.work(encoder)]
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

  describe "modals" do
    setup do
      ensure_clips()
      fresh_media()
      imported!("TV Shows", "Dark.S01E01.mkv")
      :ok
    end

    defp held(library_name, files) do
      {:ok, item} = Import.enqueue_release(library(library_name), "Dark (2017)", "fp")

      Repo.update!(
        Ecto.Changeset.change(item,
          status: "needs_match",
          message: "Some videos need to be matched by hand.",
          files: files
        )
      )
    end

    @bonus "Dark (2017)/Season 0/Beyond the Book - Season Two.mkv"

    test "marking a video as an extra asks for its kind, title and season", %{conn: conn} do
      item =
        held("TV Shows", [
          %{
            "type" => "video",
            "path" => @bonus,
            "status" => "unmatched",
            "tmdb_id" => 70_523,
            "reason" => "The name doesn't say which episode of season 0 this is.",
            "guess" => %{"title" => "Dark", "season" => 0, "episodes" => []}
          }
        ])

      {:ok, view, _} = live(conn, ~p"/config/import")
      refute has_element?(view, "dialog")

      html = view |> element("button", "Mark as extra") |> render_click()
      assert html =~ ~s(id="extra-modal")
      assert html =~ "Beyond the Book - Season Two"
      assert html =~ "Season 00/Other/Beyond the Book - Season Two.mkv"

      html =
        view
        |> form("#extra-modal form", %{"extra" => "featurette", "title" => "Book talk"})
        |> render_change()

      assert html =~ "Season 00/Featurettes/Book talk.mkv"

      view |> render_hook("close_modal", %{})
      refute has_element?(view, "dialog")

      view |> element("button", "Mark as extra") |> render_click()

      view
      |> form("#extra-modal form", %{"extra" => "featurette", "title" => "Book talk"})
      |> render_submit()

      refute has_element?(view, "dialog")

      assert %{manual: %{@bonus => choice}} = Import.get!(item.id)

      assert choice == %{
               "tmdb_id" => 70_523,
               "extra" => "featurette",
               "title" => "Book talk",
               "season" => 0
             }
    end

    test "an unpaired subtitle is matched to a video from the suggestions", %{conn: conn} do
      item =
        held("TV Shows", [
          %{
            "type" => "subtitle",
            "path" => "Dark (2017)/English.srt",
            "status" => "unpaired",
            "language" => "en",
            "reason" => "Which video is this subtitle for?",
            "suggestions" => [
              %{"path" => "Dark (2017)/a.mkv", "label" => "S01E01", "reason" => "Same episode"},
              %{"path" => "Dark (2017)/b.mkv", "label" => "S01E02", "reason" => nil}
            ]
          }
        ])

      {:ok, view, html} = live(conn, ~p"/config/import")
      assert html =~ "Suggested: S01E01 (Same episode)"

      view |> element("button", "Choose video") |> render_click()
      assert has_element?(view, "#subtitle-modal input[value='video:Dark (2017)/a.mkv'][checked]")

      view
      |> form("#subtitle-modal form", %{"target" => "video:Dark (2017)/b.mkv"})
      |> render_submit()

      assert %{manual: %{"Dark (2017)/English.srt" => %{"video" => "Dark (2017)/b.mkv"}}} =
               Import.get!(item.id)
    end

    test "an episode is picked from the show's list, the guess ticked", %{conn: conn} do
      item =
        held("TV Shows", [
          %{
            "type" => "video",
            "path" => "Dark (2017)/Dark.S01E09.mkv",
            "status" => "unmatched",
            "tmdb_id" => 70_523,
            "not_listed" => true,
            "reason" => "TMDB doesn't list S01E09 for Dark.",
            "guess" => %{"title" => "Dark", "season" => 1, "episodes" => [2]}
          }
        ])

      {:ok, view, html} = live(conn, ~p"/config/import")
      assert html =~ "Not on TMDB"

      html = view |> element("button", "Choose episode") |> render_click()
      assert html =~ "Title 1x3"
      assert has_element?(view, "#episode-modal input[value='1:2'][checked]")
      assert has_element?(view, "#episode-modal .choice--present input[value='1:1']")

      view
      |> form("#episode-modal form", %{"episodes" => ["1:2", "1:3"]})
      |> render_submit()

      assert %{manual: %{"Dark (2017)/Dark.S01E09.mkv" => choice}} = Import.get!(item.id)
      assert choice == %{"tmdb_id" => 70_523, "season" => 1, "episodes" => [2, 3]}
    end
  end
end
