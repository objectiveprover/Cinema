defmodule CinemaWeb.PlayerTest do
  use CinemaWeb.ConnCase

  import Cinema.LibraryFixtures
  alias Cinema.{Catalog, Progress, Repo}
  alias Cinema.Catalog.{Movie, Show, SubtitleFile}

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

  test "an episode picked from the list shows its still on the player", %{
    conn: conn,
    dark: dark
  } do
    e1 = Catalog.episode(dark.id, 1, 1)
    e4 = Catalog.episode(dark.id, 2, 1)
    assert e1.still_path && e4.still_path && e1.still_path != e4.still_path

    {:ok, view, _} = live(conn, ~p"/shows/#{dark.id}/s/1/e/1")
    assert render(view) =~ ~s(poster="/images/original#{e1.still_path}")

    view |> element(~s(a[href="/shows/#{dark.id}/s/2/e/1"])) |> render_click()
    poster = "/images/original#{e4.still_path}"
    assert_push_event(view, "player:load", %{poster: ^poster, item: "episode:" <> _})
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

  defp extra!(attrs) do
    Repo.insert!(
      struct(
        Cinema.Catalog.MediaFile,
        Map.merge(
          %{
            role: "extra",
            extra_kind: "featurette",
            duration: 600.0,
            original_path: "extra.mkv",
            original_name: "extra.mkv",
            size: 1,
            mtime: 0,
            imported_at: DateTime.utc_now(:second)
          },
          attrs
        )
      )
    )
  end

  test "a movie's extra plays in its player, without recording progress", %{
    conn: conn,
    alien: alien
  } do
    extra =
      extra!(%{
        library_id: alien.library_id,
        movie_id: alien.id,
        title: "Making Of",
        path: "Alien/Featurettes/Making Of.mkv"
      })

    {:ok, view, _} = live(conn, ~p"/movies/#{alien.id}")
    view |> element(~s(a[href="/movies/#{alien.id}?extra=#{extra.id}"])) |> render_click()
    assert_patch(view, ~p"/movies/#{alien.id}?extra=#{extra.id}")

    src = "/stream/#{extra.id}/"
    assert_push_event(view, "player:load", %{src: ^src <> _, item: nil, autoplay: true})
    html = render(view)
    assert html =~ "Back to the movie"
    assert html =~ "Playing"

    view |> element("a", "Back to the movie") |> render_click()
    assert_push_event(view, "player:load", %{item: "movie:" <> _})

    # Opened directly, the page starts on the extra.
    {:ok, _view, html} = live(conn, ~p"/movies/#{alien.id}?extra=#{extra.id}")
    assert html =~ ~s(data-src="/stream/#{extra.id}/)
    refute html =~ "data-item="

    # An extra that isn't this movie's goes back to the movie.
    assert {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/movies/#{alien.id}?extra=0")
    assert to == ~p"/movies/#{alien.id}"
  end

  test "a show's extra plays in its player and leads back to the episode", %{
    conn: conn,
    dark: dark
  } do
    extra =
      extra!(%{
        library_id: dark.library_id,
        show_id: dark.id,
        season_number: 1,
        title: "Bloopers",
        path: "Dark/Season 01/Featurettes/Bloopers.mkv"
      })

    {:ok, view, _} = live(conn, ~p"/shows/#{dark.id}/s/1/e/1")
    path = ~p"/shows/#{dark.id}/s/1/e/1?extra=#{extra.id}"
    view |> element(~s(a[href="#{path}"])) |> render_click()
    assert_patch(view, path)
    assert_push_event(view, "player:load", %{item: nil, autoplay: true})

    html = render(view)
    assert html =~ "Bloopers</h2>"
    refute html =~ "episode--current"

    view |> element("a", "Back to S01E01") |> render_click()
    assert_push_event(view, "player:load", %{item: "episode:" <> _})
    assert render(view) =~ "episode--current"

    # The show's own address keeps the extra on its way to the next episode.
    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, ~p"/shows/#{dark.id}?extra=#{extra.id}")

    assert to == path
  end

  describe "subtitles" do
    setup %{alien: alien} do
      file = Catalog.movie_files(alien).versions |> hd()

      english =
        Repo.insert!(%SubtitleFile{
          file_id: file.id,
          path: "Alien (1979) {tmdb-348}/Alien (1979).en.srt",
          language: "en",
          source: "release"
        })

      %{movie_file: file, english: english}
    end

    test "the popup lists the stored subtitles, with OpenSubtitles under them", %{
      conn: conn,
      alien: alien
    } do
      {:ok, view, _} = live(conn, ~p"/movies/#{alien.id}")
      html = view |> element("button", "Subtitles") |> render_click()

      assert has_element?(view, "#subtitles-modal")
      assert html =~ "Next to the video"
      [list, search] = String.split(html, "Languages", parts: 2)
      assert list =~ "English"
      assert list =~ "Off"
      assert search =~ ~s(name="languages")
    end

    test "picking one shows it in the player and closes the popup", %{
      conn: conn,
      alien: alien,
      movie_file: movie_file,
      english: english
    } do
      {:ok, view, _} = live(conn, ~p"/movies/#{alien.id}")
      view |> element("button", "Subtitles") |> render_click()

      view
      |> form("#subtitles-modal form[phx-change=show]", %{track: "f#{english.id}"})
      |> render_change()

      assert_push_event(view, "player:subtitles", %{label: "English", src: src})
      assert src =~ ~r|^/stream/#{movie_file.id}/[A-Za-z0-9_-]{16}/master.m3u8$|
      refute has_element?(view, "#subtitles-modal")

      view |> element("button", "Subtitles") |> render_click()
      assert has_element?(view, "#subtitles-modal option[selected]", "English")

      # Changed from the player's own menu.
      render_hook(view, "subtitles_showing", %{"label" => nil})
      assert has_element?(view, "#subtitles-modal option[selected]", "Off")

      view
      |> form("#subtitles-modal form[phx-change=show]", %{track: "f#{english.id}"})
      |> render_change()

      view |> element("button", "Subtitles") |> render_click()
      view |> form("#subtitles-modal form[phx-change=show]", %{track: ""}) |> render_change()
      assert_push_event(view, "player:subtitles", %{label: nil})
    end

    test "a subtitle downloaded from OpenSubtitles is saved next to the video and shown", %{
      conn: conn,
      alien: alien,
      movie_file: movie_file
    } do
      Req.Test.stub(Cinema.Metadata.OpenSubtitles, fn conn ->
        case {conn.method, conn.request_path} do
          {"GET", "/api/v1/subtitles"} ->
            Req.Test.json(conn, %{
              "data" => [
                %{
                  "attributes" => %{
                    "language" => "es",
                    "release" => "Alien.1979.1080p.BluRay",
                    "moviehash_match" => false,
                    "download_count" => 10,
                    "hearing_impaired" => false,
                    "foreign_parts_only" => false,
                    "files" => [%{"file_id" => 7, "file_name" => "Alien.1979.1080p.BluRay.srt"}]
                  }
                }
              ]
            })

          {"POST", "/api/v1/login"} ->
            Req.Test.json(conn, %{"token" => "t0k3n"})

          {"POST", "/api/v1/download"} ->
            Req.Test.json(conn, %{"link" => "https://dl.example/file/7", "remaining" => 19})

          {"GET", "/file/7"} ->
            Plug.Conn.send_resp(conn, 200, "1\n00:00:01,000 --> 00:00:02,000\nHola\n")
        end
      end)

      {:ok, view, _} = live(conn, ~p"/movies/#{alien.id}")
      view |> element("button", "Subtitles") |> render_click()

      view
      |> form("#subtitles-modal form[phx-submit=search]", %{"languages" => "es"})
      |> render_submit()

      view |> element("#subtitles-modal button", "Download") |> render_click()

      assert render(view) =~ "Saved Alien (1979).es.srt next to the video."
      assert_push_event(view, "player:subtitles", %{label: "Spanish", src: "/stream/" <> _})

      dir = Cinema.Libraries.dir(Cinema.LibraryFixtures.library("Movies"))
      assert File.read!(Path.join(dir, "Alien (1979) {tmdb-348}/Alien (1979).es.srt")) =~ "Hola"
      assert Enum.map(Cinema.Subtitles.tracks(movie_file), & &1.name) == ["English", "Spanish"]

      view |> element("button", "Subtitles") |> render_click()
      assert has_element?(view, "#subtitles-modal option[selected]", "Spanish")
    end
  end

  describe "versions" do
    setup %{alien: alien, dark: dark} do
      keep_both!("Movies", {"Alien.1979.1080p.mp4", :hd})
      keep_both!("TV Shows", {"Dark.S01E01.1080p.mp4", :hd})
      %{alien: alien, dark: dark}
    end

    test "a movie plays its best version; another one is picked in the version dropdown", %{
      conn: conn,
      alien: alien
    } do
      [best, other] = Catalog.movie_files(alien).versions
      assert best.height > other.height

      extra =
        extra!(%{
          library_id: alien.library_id,
          movie_id: alien.id,
          title: "Trailer",
          path: "Alien/Trailers/Trailer.mkv"
        })

      {:ok, view, html} = live(conn, ~p"/movies/#{alien.id}")
      assert html =~ "/stream/#{best.id}/"

      assert has_element?(view, "#version-form option[selected]", "1080p")
      assert has_element?(view, ~s(#version-form option[value="#{other.id}"]), "MKV")

      view |> form("#version-form", %{file_id: other.id}) |> render_change()

      assert_patch(view, ~p"/movies/#{alien.id}?version=#{other.id}")
      assert_push_event(view, "player:load", %{src: "/stream/" <> src, resume: true})
      assert String.starts_with?(src, "#{other.id}/")
      assert has_element?(view, ~s(#version-form option[selected][value="#{other.id}"]))

      # The pick stays while an extra plays and after.
      render_patch(view, ~p"/movies/#{alien.id}?extra=#{extra.id}")
      assert_push_event(view, "player:load", %{item: nil})
      render_patch(view, ~p"/movies/#{alien.id}")
      assert_push_event(view, "player:load", %{src: "/stream/" <> src, resume: false})
      assert String.starts_with?(src, "#{other.id}/")
    end

    test "each file in the movie's files plays it, except the one in the player", %{
      conn: conn,
      alien: alien
    } do
      [best, other] = Catalog.movie_files(alien).versions
      {:ok, view, _} = live(conn, ~p"/movies/#{alien.id}")

      refute has_element?(view, ~s(a[href="/movies/#{alien.id}?version=#{best.id}"]))

      view
      |> element(~s(a[href="/movies/#{alien.id}?version=#{other.id}"]), other.path)
      |> render_click()

      assert_patch(view, ~p"/movies/#{alien.id}?version=#{other.id}")
      assert_push_event(view, "player:load", %{src: "/stream/" <> src})
      assert String.starts_with?(src, "#{other.id}/")
      assert has_element?(view, ~s(a[href="/movies/#{alien.id}?version=#{best.id}"]), best.path)
      refute has_element?(view, ~s(a[href="/movies/#{alien.id}?version=#{other.id}"]))
    end

    test "removing the version that plays plays the best one left", %{conn: conn, alien: alien} do
      [best, other] = Catalog.movie_files(alien).versions
      {:ok, view, _} = live(conn, ~p"/movies/#{alien.id}?version=#{best.id}")

      view
      |> element(~s(button[phx-click="remove_file"][phx-value-id="#{best.id}"]))
      |> render_click()

      assert_push_event(view, "player:load", %{src: "/stream/" <> src})
      assert String.starts_with?(src, "#{other.id}/")
      refute has_element?(view, "#version-form")
    end

    test "an episode with two versions can play either", %{conn: conn, dark: dark} do
      e1 = Catalog.episode(dark.id, 1, 1)
      [best, other] = Catalog.episode_versions(dark)[e1.id]
      assert best.height > other.height

      {:ok, view, html} = live(conn, ~p"/shows/#{dark.id}/s/1/e/1")
      assert html =~ "/stream/#{best.id}/"
      assert has_element?(view, "button", "Remove version")

      view |> form("#version-form", %{file_id: other.id}) |> render_change()

      assert_patch(view, ~p"/shows/#{dark.id}/s/1/e/1?version=#{other.id}")
      assert_push_event(view, "player:load", %{src: "/stream/" <> src, resume: true})
      assert String.starts_with?(src, "#{other.id}/")

      # Another episode has one file: no choice there.
      render_patch(view, ~p"/shows/#{dark.id}/s/2/e/1")
      refute has_element?(view, "#version-form")
      assert has_element?(view, "button", "Remove episode")
    end
  end

  describe "parts" do
    setup %{alien: alien, dark: dark} do
      join!("TV Shows", {"Dark.S02E01.B.mkv", :hd}, %{"as" => "part"})
      join!("Movies", {"Alien.1979.pt2.mkv", :hd}, %{"as" => "part"})
      # Ten minutes each, so a position can be in either part.
      Repo.update_all(Cinema.Catalog.MediaFile, set: [duration: 600.0])
      %{alien: alien, dark: dark}
    end

    test "an episode in two parts plays them one after another, as one", %{conn: conn, dark: dark} do
      e = Catalog.episode(dark.id, 2, 1)
      [%{parts: [p1, p2]}] = Catalog.episode_versions(dark)[e.id]

      {:ok, view, html} = live(conn, ~p"/shows/#{dark.id}/s/2/e/1")
      assert html =~ "/stream/#{p1.id}/"
      assert html =~ ~s(data-offset="0.0")
      assert html =~ ~s(data-total="1200.0")
      assert html =~ ~s(data-last="false")
      assert has_element?(view, ".now__code", "Part 1 of 2")

      # The player says where it is in the whole episode; the next part
      # plays when one ends.
      render_hook(view, "progress", %{
        "item" => "episode:#{e.id}",
        "position" => 599.0,
        "duration" => 1200.0,
        "ended" => false
      })

      render_hook(view, "part_ended", %{})

      assert_push_event(view, "player:load", %{
        src: "/stream/" <> src,
        start: +0.0,
        offset: 600.0,
        total: 1200.0,
        last: true,
        autoplay: true,
        resume: false
      })

      assert String.starts_with?(src, "#{p2.id}/")
      assert has_element?(view, ".now__code", "Part 2 of 2")
      refute Progress.get("episode", e.id).finished

      # After the last part, the episode is watched.
      render_hook(view, "progress", %{
        "item" => "episode:#{e.id}",
        "position" => 1200.0,
        "duration" => 1200.0,
        "ended" => true
      })

      assert Progress.get("episode", e.id).finished
    end

    test "it resumes in the part where it was left", %{conn: conn, dark: dark} do
      e = Catalog.episode(dark.id, 2, 1)
      [%{parts: [_p1, p2]}] = Catalog.episode_versions(dark)[e.id]
      Progress.record("episode", e.id, 900.0, 1200.0)

      {:ok, view, html} = live(conn, ~p"/shows/#{dark.id}/s/2/e/1")
      assert html =~ "/stream/#{p2.id}/"
      assert html =~ ~s(data-start="300.0")
      assert html =~ ~s(data-offset="600.0")
      assert has_element?(view, ".now__code", "Part 2 of 2")
    end

    test "a movie in two parts too, listed as one file", %{conn: conn, alien: alien} do
      [%{parts: [p1, p2]}] = Catalog.movie_files(alien).versions
      {:ok, view, html} = live(conn, ~p"/movies/#{alien.id}")
      assert html =~ "/stream/#{p1.id}/"
      assert has_element?(view, ".masthead__end", "Part 1 of 2")
      assert has_element?(view, ".list", "Imported as Alien.1979.mkv, Alien.1979.pt2.mkv")

      render_hook(view, "part_ended", %{})
      assert_push_event(view, "player:load", %{src: "/stream/" <> src, offset: 600.0, last: true})
      assert String.starts_with?(src, "#{p2.id}/")

      # The last part ending is the end.
      render_hook(view, "part_ended", %{})
      refute_push_event(view, "player:load", %{})
    end
  end

  # Imports another version of something in the library: another quality.
  defp keep_both!(library, file), do: join!(library, file, %{"as" => "quality"})

  # Imports another file of something in the library, joined as `choice` says.
  defp join!(library, {path, _} = file, choice) do
    drop(library, [file])
    item = import!(library, path)
    assert [%{"status" => "conflict", "tmdb_id" => tmdb_id}] = item.files

    {:ok, item} =
      Cinema.Import.choose(
        Cinema.Import.get!(item.id),
        path,
        Map.put(choice, "tmdb_id", tmdb_id)
      )

    assert %{status: "done"} = Cinema.Import.Run.run(item)
  end
end
