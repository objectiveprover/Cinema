defmodule CinemaWeb.ConfigLiveTest do
  use CinemaWeb.ConnCase

  alias Cinema.{Import, Libraries, Paths, Repo}

  import Cinema.LibraryFixtures,
    only: [
      drop: 2,
      ensure_clips: 0,
      fresh_media: 0,
      import!: 2,
      imported!: 2,
      library: 1,
      library_files: 1
    ]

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

  test "the libraries, trash and storage say how much space they take", %{conn: conn} do
    [movies, shows] = Libraries.list()

    write = fn path, bytes ->
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, :binary.copy("x", bytes))
    end

    write.(Path.join(Libraries.dir(movies), "Heat (1995)/Heat (1995).mkv"), 2_600_000)
    write.(Path.join(Libraries.dir(shows), "Dark (2017)/Season 01/a.mkv"), 1_400_000)
    write.(Path.join([Paths.trash_dir(), "2026-11-27 120000 Movies", "Alien.mkv"]), 7_000_000)

    {:ok, view, _} = live(conn, ~p"/config/libraries")
    html = render_async(view)
    assert html =~ ~r/Libraries\s*<span class="count">4 MB</
    assert html =~ ~r/<span class="num">3 MB</
    assert html =~ ~r/<span class="num">1 MB</

    {:ok, _view, html} = live(conn, ~p"/config/trash")
    assert html =~ ~r/Trash\s*<span class="count">7 MB</

    {:ok, view, _} = live(conn, ~p"/config/status")
    assert render_async(view) =~ ~r/<dd class="small muted num">11 MB</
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
            "embedded_title" => "HEAT_DISC_1",
            "candidates" => [
              %{"tmdb_id" => 949, "title" => "Heat", "year" => 1995, "poster_path" => nil}
            ]
          }
        ]
      )
    )

    {:ok, view, html} = live(conn, ~p"/config/import")
    assert html =~ "More than one movie could be"
    assert html =~ "Title in the file: HEAT_DISC_1"
    assert html =~ "Use this"

    view |> element("button", "Use this") |> render_click()

    assert %{status: "waiting", manual: %{"Heat.mkv" => %{"tmdb_id" => 949}}} =
             Import.get!(item.id)
  end

  test "recent imports are listed by title, linking to its page", %{conn: conn} do
    ensure_clips()
    fresh_media()
    imported!("Movies", "Alien.1979.mkv")
    imported!("TV Shows", "Dark.S01E01.mkv")
    alien = Repo.get_by!(Cinema.Catalog.Movie, tmdb_id: 348)
    dark = Repo.get_by!(Cinema.Catalog.Show, tmdb_id: 70_523)

    {:ok, view, html} = live(conn, ~p"/config/import")
    assert has_element?(view, ~s(a[href="/movies/#{alien.id}"]), "Alien (1979)")
    assert has_element?(view, ~s(a[href="/shows/#{dark.id}"]), "Dark (2017)")
    refute html =~ "Alien.1979.mkv"
  end

  test "recent imports say how many videos and subtitles they brought in", %{conn: conn} do
    ensure_clips()
    fresh_media()

    drop("TV Shows", [
      {"Dark.S01E01/Dark.S01E01.mkv", :video},
      {"Dark.S01E01/Dark.S01E01.en.srt", "1\n00:00:01,000 --> 00:00:02,000\nHi\n"}
    ])

    assert %{status: "done"} = import!("TV Shows", "Dark.S01E01")
    drop("TV Shows", [{"Dark.S01E01.WEB.es.srt", "1\n00:00:01,000 --> 00:00:02,000\nHola\n"}])
    assert %{status: "done"} = import!("TV Shows", "Dark.S01E01.WEB.es.srt")

    {:ok, _view, html} = live(conn, ~p"/config/import")
    assert html =~ "1 video, 1 subtitle"
    assert html =~ ~r{>TV Shows</span>\s*<span[^>]*>1 subtitle</span>}

    # Both imports link to the show; neither shows its inbox name.
    dark = Repo.get_by!(Cinema.Catalog.Show, tmdb_id: 70_523)
    assert links(html, ~p"/shows/#{dark.id}") == 2
    refute html =~ "Dark.S01E01.WEB.es.srt"
  end

  test "an older import of subtitles alone links to the title its name clearly points to",
       %{conn: conn} do
    ensure_clips()
    fresh_media()
    imported!("TV Shows", "Dark.S01E01.mkv")
    dark = Repo.get_by!(Cinema.Catalog.Show, tmdb_id: 70_523)
    shows = library("TV Shows")

    # As recorded before the title was: no titles.
    for name <- ["Dark 1080p", "Darker 1080p"] do
      Repo.insert!(%Cinema.Import.Item{
        library_id: shows.id,
        inbox_path: name,
        fingerprint: name,
        status: "done",
        result: %{"titles" => [], "videos" => 0, "subtitles" => 1, "trashed" => 0}
      })
    end

    {:ok, _view, html} = live(conn, ~p"/config/import")
    # The video's import and "Dark 1080p" link to Dark; "Darker" matches nothing.
    assert links(html, ~p"/shows/#{dark.id}") == 2
    refute html =~ ~r/>\s*Dark 1080p/
    assert html =~ "Darker 1080p"
  end

  defp links(html, href), do: length(String.split(html, ~s(href="#{href}"))) - 1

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

      view |> element("button[phx-click=open_edit]") |> render_click()
      html = view |> element("#edit-modal button", "Mark as extra") |> render_click()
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

      view |> element("button[phx-click=open_edit]") |> render_click()
      view |> element("#edit-modal button", "Mark as extra") |> render_click()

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

    test "a file is moved to another season from Edit, keeping its episode number", %{conn: conn} do
      item =
        held("TV Shows", [
          %{
            "type" => "video",
            "path" => "Dark (2017)/Dark.S01E09.mkv",
            "status" => "unmatched",
            "tmdb_id" => 70_523,
            "season" => 1,
            "not_listed" => true,
            "reason" => "TMDB doesn't list S01E09 for Dark.",
            "guess" => %{"title" => "Dark", "season" => 1, "episodes" => [2]}
          }
        ])

      {:ok, view, html} = live(conn, ~p"/config/import")
      assert html =~ "Not on TMDB"
      refute html =~ "Choose episode"

      html = view |> element("button[phx-click=open_edit]") |> render_click()
      assert html =~ ~s(id="edit-modal")
      assert has_element?(view, "#move-season-form option[selected]", "Season 1")
      assert has_element?(view, "#move-season-form option", "Specials")

      view |> form("#move-season-form", %{season: "2"}) |> render_change()
      refute has_element?(view, "dialog")

      assert %{manual: %{"Dark (2017)/Dark.S01E09.mkv" => choice}} = Import.get!(item.id)
      assert choice == %{"tmdb_id" => 70_523, "season" => 2}
    end

    test "a season to settle lists all its files; a matched one is a single row",
         %{conn: conn} do
      video = fn path, season, extra ->
        Map.merge(
          %{
            "type" => "video",
            "path" => "Dark (2017)/#{path}",
            "tmdb_id" => 70_523,
            "season" => season,
            "guess" => %{"title" => "Dark", "season" => season, "episodes" => [1]}
          },
          extra
        )
      end

      held("TV Shows", [
        video.("Dark.S01E01.mkv", 1, %{
          "status" => "matched",
          "episode_label" => "S01E01 · Title 1x1"
        }),
        video.("Dark.S01E09.mkv", 1, %{"status" => "unmatched", "reason" => "Not listed."}),
        video.("Dark.S02E01.mkv", 2, %{
          "status" => "matched",
          "episode_label" => "S02E01 · Title 2x1"
        }),
        video.("Dark.S02E02.mkv", 2, %{"status" => "matched", "episode_label" => "S02E02"}),
        video.("Dark.S02.Making.Of.mkv", 2, %{"status" => "matched", "extra" => "featurette"})
      ])

      {:ok, view, html} = live(conn, ~p"/config/import")
      # The season with one to settle lists every file, matched ones too.
      assert html =~ "S01E01 · Title 1x1"
      assert html =~ "Dark (2017)/Dark.S01E01.mkv"
      assert html =~ "Dark (2017)/Dark.S01E09.mkv"
      # Matched rows have no actions; only the one to settle can be edited.
      assert view |> element("button[phx-click=open_edit]") |> has_element?()

      # A season that's all matched is its head alone, its videos counted.
      refute html =~ "S02E01 · Title 2x1"
      refute html =~ "Dark (2017)/Dark.S02E01.mkv"
      assert has_element?(view, ".attention-season__head", "2 episodes, 1 extra")
      assert has_element?(view, ".attention-season__head .tag", "Matched")
      assert has_element?(view, "button[phx-click=open_season_edit][phx-value-season='2']")
    end

    test "a season's Edit moves episodes to other seasons, saved together", %{conn: conn} do
      file = fn path, episode ->
        %{
          "type" => "video",
          "path" => "Dark (2017)/#{path}",
          "status" => "unmatched",
          "tmdb_id" => 70_523,
          "season" => 1,
          "reason" => "Not listed.",
          "guess" => %{"title" => "Dark", "season" => 1, "episodes" => [episode]}
        }
      end

      item =
        held("TV Shows", [
          file.("Dark.S01E08.mkv", 8),
          file.("Dark.S01E09.mkv", 9),
          file.("Dark.S01E10.mkv", 10)
        ])

      {:ok, view, _} = live(conn, ~p"/config/import")
      view |> element("button[phx-click=open_season_edit]", "Edit") |> render_click()
      assert has_element?(view, "#season-edit-modal .modal-row", "Episodes")
      refute has_element?(view, "#season-edit-modal button", "Save")

      # Every other season of the show, not the one it's in.
      assert has_element?(view, "#move-episode-0 option[selected]", "Stays in Season 1")
      refute has_element?(view, "#move-episode-0 option", "To Season 1")
      assert has_element?(view, "#move-episode-0 option", "To Specials")

      # Each episode's dropdown, in the season's order: E08, E09, E10.
      move = fn i, season ->
        view |> form("#move-episode-#{i}", %{season: season}) |> render_change()
      end

      assert has_element?(view, ~s{#move-episode-1 input[value="Dark (2017)/Dark.S01E09.mkv"]})

      move.(1, "2")
      assert has_element?(view, "#season-edit-modal option[selected]", "To Season 2")

      # Back where it was, then moved again.
      move.(2, "0")
      move.(2, "")
      assert has_element?(view, "#season-edit-modal button", "Save")
      move.(2, "2")

      view |> element("#season-edit-modal button", "Save") |> render_click()
      refute has_element?(view, "dialog")

      manual = Import.get!(item.id).manual
      assert manual["Dark (2017)/Dark.S01E09.mkv"] == %{"tmdb_id" => 70_523, "season" => 2}
      assert manual["Dark (2017)/Dark.S01E10.mkv"] == %{"tmdb_id" => 70_523, "season" => 2}
      refute Map.has_key?(manual, "Dark (2017)/Dark.S01E08.mkv")
    end

    test "a show is listed once, with its type, over all its releases", %{conn: conn} do
      terror = fn season ->
        %{
          "type" => "video",
          "path" => "The Terror S0#{season}/The.Terror.S0#{season}E09.mkv",
          "status" => "unmatched",
          "tmdb_id" => 75_191,
          "season" => season,
          "reason" => "Not listed.",
          "guess" => %{"title" => "The Terror", "season" => season, "episodes" => [9]}
        }
      end

      for {name, season} <- [{"The Terror S01", 1}, {"The Terror S02", 2}] do
        {:ok, item} = Import.enqueue_release(library("TV Shows"), name, "fp-#{season}")

        Repo.update!(Ecto.Changeset.change(item, status: "needs_match", files: [terror.(season)]))
      end

      {:ok, view, html} = live(conn, ~p"/config/import")
      assert html =~ "The Terror S01/The.Terror.S01E09.mkv"
      assert html =~ "The Terror S02/The.Terror.S02E09.mkv"
      assert view |> element("select[name=kind]") |> has_element?()
      assert html |> String.split(~s(name="kind")) |> length() == 2
      assert html |> String.split(~s(<h3 class="release__name">The Terror</h3>)) |> length() == 2

      # Two seasons, each an h4 with its Edit; no release headings between.
      assert has_element?(view, "h4", "Season 1")
      assert has_element?(view, "h4", "Season 2")
      assert has_element?(view, "button[phx-click=open_season_edit][phx-value-season='1']")
      assert has_element?(view, "button[phx-click=open_season_edit][phx-value-season='2']")
      refute has_element?(view, ".release")
    end

    test "a season matched by hand to another entry stays in its series", %{conn: conn} do
      file = fn path, season, tmdb_id ->
        %{
          "type" => "video",
          "path" => "The Terror/#{path}",
          "status" => "unmatched",
          "tmdb_id" => tmdb_id,
          "season" => season,
          "reason" => "Not listed.",
          "guess" => %{"title" => "The Terror", "season" => season, "episodes" => [4]}
        }
      end

      {:ok, item} = Import.enqueue_release(library("TV Shows"), "The Terror", "fp")

      Repo.update!(
        Ecto.Changeset.change(item,
          status: "needs_match",
          files: [
            file.("The.Terror.S01E04.mkv", 1, 75_191),
            file.("The.Terror.S03E04.mkv", 3, 245_703),
            # Its name gives no season: listed under the series, in no season.
            %{
              "type" => "video",
              "path" => "The Terror/The Terror - Pilot.mkv",
              "status" => "unmatched",
              "tmdb_id" => 75_191,
              "reason" => "The name doesn't say which episode this is.",
              "guess" => %{"title" => "The Terror"}
            }
          ]
        )
      )

      {:ok, view, html} = live(conn, ~p"/config/import")
      assert html |> String.split(~s(name="kind")) |> length() == 2
      assert has_element?(view, "#show-kind-#{library("TV Shows").id}-75191")
      assert has_element?(view, "h4", "Season 3")
      assert html =~ "The Terror - Pilot.mkv"
      refute has_element?(view, "h4", "Episodes")

      view |> element("button[phx-value-season='3']", "Edit") |> render_click()

      view
      |> element("#season-edit-modal button[phx-value-tmdb_id='245703']")
      |> render_click()

      # The season's file is matched to the series again, read from the entry.
      assert %{manual: %{"The Terror/The.Terror.S03E04.mkv" => %{"tmdb_id" => 75_191}}} =
               Import.get!(item.id)

      show = Import.show(library("TV Shows"), 75_191)
      assert Cinema.Catalog.SeasonSource.target(show, 3) == {245_703, 1}
    end

    test "a season's Edit matches every file of the season to the show", %{conn: conn} do
      file = fn path, season, extra ->
        Map.merge(
          %{
            "type" => "video",
            "path" => "Dark 2017-2020/#{path}",
            "guess" => %{"title" => "Dark", "year" => 2020, "season" => season, "episodes" => [1]}
          },
          extra
        )
      end

      ambiguous = %{
        "status" => "unmatched",
        "reason" => "TMDB has one show for “Dark (2020)”, but it doesn't quite match.",
        "candidates" => [%{"tmdb_id" => 70_523, "title" => "Dark", "year" => 2017}]
      }

      item =
        held("TV Shows", [
          file.("S01/Dark_S01E01.mkv", 1, ambiguous),
          file.("S01/Dark_S01E02.mkv", 1, ambiguous),
          file.("S02/Dark_S02E01.mkv", 2, %{
            "status" => "matched",
            "tmdb_id" => 70_523,
            "season" => 2,
            "episode_label" => "S02E01 · Title 2x1"
          })
        ])

      {:ok, view, _} = live(conn, ~p"/config/import")
      view |> element("button[phx-value-season='1']", "Edit") |> render_click()

      view
      |> element("#season-edit-modal button[phx-value-tmdb_id='70523']", "This show")
      |> render_click()

      refute has_element?(view, "dialog")

      manual = Import.get!(item.id).manual
      assert manual["Dark 2017-2020/S01/Dark_S01E01.mkv"] == %{"tmdb_id" => 70_523}
      assert manual["Dark 2017-2020/S01/Dark_S01E02.mkv"] == %{"tmdb_id" => 70_523}
      refute Map.has_key?(manual, "Dark 2017-2020/S02/Dark_S02E01.mkv")
    end

    test "an anthology's season is found as an entry of its own, then imported", %{conn: conn} do
      terror = "The Terror (2018) {tmdb-75191}"

      drop("TV Shows", [
        {"#{terror}/The.Terror.S03E01.mkv", :video},
        {"#{terror}/The.Terror.S03E02.mkv", :video}
      ])

      item = import!("TV Shows", terror)
      assert item.status == "needs_match"

      {:ok, view, html} = live(conn, ~p"/config/import")
      assert html =~ "The Terror"
      assert has_element?(view, "h4", "Season 3")

      view
      |> form("#show-kind-#{library("TV Shows").id}-75191", %{"kind" => "anthology"})
      |> render_change()

      assert Import.show(library("TV Shows"), 75_191).kind == "anthology"

      html = view |> element("button[phx-click=open_season_edit]", "Edit") |> render_click()
      assert html =~ "Edit Season 3"
      assert has_element?(view, "#season-edit-modal .modal-row", "Find on TMDB")
      # The show itself is offered too, marked; so is the entry starting with its name.
      assert has_element?(
               view,
               "#season-edit-modal button[phx-value-tmdb_id='75191']",
               "This show"
             )

      refute has_element?(
               view,
               "#season-edit-modal button[phx-value-tmdb_id='245703']",
               "This show"
             )

      view
      |> element("#season-edit-modal button[phx-value-tmdb_id='245703']")
      |> render_click()

      refute has_element?(view, "dialog")

      assert %{status: "done"} = Cinema.Import.Run.run(Import.get!(item.id))

      assert "#{terror}/Season 03/The Terror (2018) - S03E01 - Title 1x1.mkv" in library_files(
               "TV Shows"
             )
    end
  end
end
