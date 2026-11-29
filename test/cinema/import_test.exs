defmodule Cinema.ImportTest do
  use Cinema.DataCase

  alias Cinema.{Catalog, Import, Libraries}
  alias Cinema.Catalog.{MediaFile, Movie, Show, SubtitleFile}
  alias Cinema.Import.{Item, Run}

  import Cinema.LibraryFixtures

  setup_all do
    ensure_clips()
  end

  setup :fresh_media

  setup do
    Process.put(:fake_tmdb_notify, true)
    :ok
  end

  @srt "1\n00:00:01,000 --> 00:00:02,000\nHi\n"

  defp file_row(item, path), do: Enum.find(item.files, &(&1["path"] == path))

  # A release put in the queue, not run yet.
  defp enqueued(library_name, release) do
    library = library(library_name)
    inbox = Libraries.inbox(library)
    files = Cinema.Import.Release.files(Path.join(inbox, release), inbox)

    {:ok, item} =
      Import.enqueue_release(library, release, Cinema.Import.Release.fingerprint(files))

    item
  end

  defp tmdb_requests do
    receive do
      {:tmdb_request, path, _} -> [path | tmdb_requests()]
    after
      0 -> []
    end
  end

  describe "a movie release" do
    test "is catalogued and organized, with subtitles, extras and samples; junk goes to the trash" do
      drop("Movies", [
        {"Heat.1995.1080p.BluRay.x264-GRP/heat.mkv", :video},
        {"Heat.1995.1080p.BluRay.x264-GRP/heat.en.srt", "1\n00:00:01,000 --> 00:00:02,000\nHi\n"},
        {"Heat.1995.1080p.BluRay.x264-GRP/heat.es.forced.srt",
         "1\n00:00:01,000 --> 00:00:02,000\nHola\n"},
        {"Heat.1995.1080p.BluRay.x264-GRP/Featurettes/Making Of.mkv", :video},
        {"Heat.1995.1080p.BluRay.x264-GRP/Sample/heat-sample.mkv", :video},
        {"Heat.1995.1080p.BluRay.x264-GRP/heat.nfo", "info"}
      ])

      item = import!("Movies", "Heat.1995.1080p.BluRay.x264-GRP")

      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))

      assert library_files("Movies") == [
               "Heat (1995) {tmdb-949}/Featurettes/Making Of.mkv",
               "Heat (1995) {tmdb-949}/Heat (1995).en.srt",
               "Heat (1995) {tmdb-949}/Heat (1995).es.forced.srt",
               "Heat (1995) {tmdb-949}/Heat (1995).mkv",
               "Heat (1995) {tmdb-949}/Other/sample.mkv"
             ]

      refute File.exists?(
               Path.join(Libraries.inbox(library("Movies")), "Heat.1995.1080p.BluRay.x264-GRP")
             )

      assert trash_files() == ["heat.nfo"]

      movie = Repo.get_by!(Movie, tmdb_id: 949)
      assert movie.title == "Heat" and movie.year == 1995 and movie.certification == "R"
      assert movie.genres == ["Action", "Crime"]

      main = Repo.get_by!(MediaFile, role: "movie", movie_id: movie.id)
      assert main.original_name == "heat.mkv"
      assert main.original_path == "Inbox/Movies/Heat.1995.1080p.BluRay.x264-GRP/heat.mkv"
      assert main.video_codec == "h264" and main.width == 320 and main.duration > 0.9

      assert [%{language: "en", forced: false}, %{language: "es", forced: true}] =
               Repo.all(
                 from s in SubtitleFile, where: s.file_id == ^main.id, order_by: s.language
               )

      assert Repo.aggregate(from(f in MediaFile, where: f.role == "extra"), :count) == 2
    end

    test "a release can be a single loose file" do
      drop("Movies", [{"The.Matrix.1999.2160p.mkv", :video}])
      assert %{status: "done"} = import!("Movies", "The.Matrix.1999.2160p.mkv")
      assert library_files("Movies") == ["The Matrix (1999) {tmdb-603}/The Matrix (1999).mkv"]
    end

    test "uses the original title when it's in Latin script" do
      drop("Movies", [{"Amelie.2001.mkv", :video}])
      assert %{status: "done"} = import!("Movies", "Amelie.2001.mkv")

      assert library_files("Movies") == [
               "Le Fabuleux Destin d'Amélie Poulain (2001) {tmdb-194}/Le Fabuleux Destin d'Amélie Poulain (2001).mkv"
             ]
    end
  end

  describe "a TV release" do
    test "unevenly nested packs end up in one standard layout" do
      drop("TV Shows", [
        {"Dark.S01-S02.1080p/Dark.S01/Disc 1/Dark.S01E01.mkv", :video},
        {"Dark.S01-S02.1080p/Dark.S01/Disc 2/dark.s01e02e03.mkv", :video},
        {"Dark.S01-S02.1080p/Season 2/02.mkv", :video},
        {"Dark.S01-S02.1080p/Specials/Dark.S00E01.mkv", :video},
        {"Dark.S01-S02.1080p/Season 2/Extras/Bloopers.mkv", :video},
        {"Dark.S01-S02.1080p/Dark.S01/Subs/Dark.S01E01.eng.srt",
         "1\n00:00:01,000 --> 00:00:02,000\nHi\n"}
      ])

      item = import!("TV Shows", "Dark.S01-S02.1080p")
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))

      assert library_files("TV Shows") == [
               "Dark (2017) {tmdb-70523}/Season 00/Dark (2017) - S00E01 - Title 0x1.mkv",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.en.srt",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.mkv",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02-E03 - Title 1x3.mkv",
               "Dark (2017) {tmdb-70523}/Season 02/Dark (2017) - S02E02.mkv",
               "Dark (2017) {tmdb-70523}/Season 02/Other/Bloopers.mkv"
             ]

      show = Repo.get_by!(Show, tmdb_id: 70_523)

      assert Repo.aggregate(
               from(e in Cinema.Catalog.Episode, where: e.show_id == ^show.id),
               :count
             ) == 6

      double =
        Repo.get_by!(MediaFile, original_name: "dark.s01e02e03.mkv") |> Repo.preload(:episodes)

      assert Enum.map(double.episodes, & &1.episode_number) |> Enum.sort() == [2, 3]
    end

    test "a pack named with the years the show ran is matched by its first year" do
      pack = "Dark 2017-2020 [S01-02]"

      drop("TV Shows", [
        {"#{pack}/S01/Dark_S01E01 [1080p.WEB-DL.H265-FT] [Grp].mkv", :video},
        {"#{pack}/S02/Dark_S02E01 [1080p.WEB-DL.H265-FT] [Grp].mkv", :video}
      ])

      item = import!("TV Shows", pack)
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))

      assert library_files("TV Shows") == [
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.mkv",
               "Dark (2017) {tmdb-70523}/Season 02/Dark (2017) - S02E01 - Title 2x1.mkv"
             ]
    end

    test "a lone show that doesn't quite match isn't called one of many" do
      drop("TV Shows", [{"Attack on Titan (2020)/Attack.on.Titan.S01E01.mkv", :video}])
      item = import!("TV Shows", "Attack on Titan (2020)")

      assert item.status == "needs_match"
      assert [%{"reason" => reason, "candidates" => [%{"tmdb_id" => 1429}]}] = item.files

      assert reason ==
               "TMDB has one show for “Attack on Titan (2020)”, but it doesn't quite match."
    end

    test "absolute numbers count through the seasons" do
      drop("TV Shows", [{"[Grp] Attack on Titan - 04 [1080p].mkv", :video}])
      assert %{status: "done"} = import!("TV Shows", "[Grp] Attack on Titan - 04 [1080p].mkv")

      assert library_files("TV Shows") == [
               "Attack on Titan (2013) {tmdb-1429}/Season 02/Attack on Titan (2013) - S02E01 - Title 2x1.mkv"
             ]
    end

    test "absolute numbers follow TMDB's absolute episode group when there is one" do
      drop("TV Shows", [{"[Grp] Detective Conan - 01.mkv", :video}])
      assert %{status: "done"} = import!("TV Shows", "[Grp] Detective Conan - 01.mkv")
      assert [path] = library_files("TV Shows")
      assert path =~ "S02E01"
    end

    test "a special without a number is the episode its name calls by name" do
      drop("TV Shows", [
        {"Kojak (1973)/Season 0/Movie - Kojak 1987 (The Price of Justice).mp4", :video},
        {"Kojak (1973)/Season 0/Movie - Kojak 1989 (Ariana).mp4", :video}
      ])

      item = import!("TV Shows", "Kojak (1973)")
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))

      assert library_files("TV Shows") == [
               "Kojak (1973) {tmdb-90100}/Season 00/Kojak (1973) - S00E02 - Kojak - The Price of Justice.mp4",
               "Kojak (1973) {tmdb-90100}/Season 00/Kojak (1973) - S00E03 - Kojak - Ariana.mp4"
             ]
    end

    test "a special whose name matches no episode is held for the user" do
      drop("TV Shows", [{"Kojak (1973)/Specials/Movie - Kojak 1990 (None So Blind).mp4", :video}])
      item = import!("TV Shows", "Kojak (1973)")

      assert item.status == "needs_match"
      assert [%{"status" => "unmatched", "season" => 0, "reason" => reason} = file] = item.files
      assert reason == "The name doesn't say which episode of season 0 this is."
      refute file["not_listed"]
    end

    test "an episode TMDB doesn't list is held for the user" do
      drop("TV Shows", [{"Dark.S01E09.mkv", :video}])
      item = import!("TV Shows", "Dark.S01E09.mkv")
      assert item.status == "needs_match"

      assert [%{"status" => "unmatched", "reason" => reason, "not_listed" => true}] =
               item.files

      assert reason =~ "S01E09"

      # Trying again asks TMDB again, for the show and just that season.
      _ = tmdb_requests()
      {:ok, item} = Import.retry(Import.get!(item.id))
      assert %{status: "needs_match"} = Run.run(item)
      assert Enum.sort(tmdb_requests()) == ["/3/tv/70523", "/3/tv/70523/season/1"]

      item = Import.get!(item.id)

      {:ok, item} =
        Import.choose(item, "Dark.S01E09.mkv", %{
          "tmdb_id" => "70523",
          "season" => "1",
          "episodes" => "3"
        })

      assert %{status: "done"} = Run.run(item)
      assert [path] = library_files("TV Shows")
      assert path =~ "S01E03"
    end
  end

  describe "episodes the stored data doesn't list" do
    test "make Cinema ask TMDB again, once per show, and import" do
      imported!("TV Shows", "Dark.S01E01.mkv")
      _ = tmdb_requests()

      shows = Cinema.FakeTMDB.shows()
      Process.put(:fake_tmdb_shows, put_in(shows, [70_523, "seasons", 3], 2))

      drop("TV Shows", [
        {"Dark.S03.1080p/Dark.S03E01.1080p.mkv", :video},
        {"Dark.S03.1080p/Dark.S03E02.1080p.mkv", :video}
      ])

      item = import!("TV Shows", "Dark.S03.1080p")
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))
      assert Enum.sort(tmdb_requests()) == ["/3/tv/70523", "/3/tv/70523/season/3"]

      assert "Dark (2017) {tmdb-70523}/Season 03/Dark (2017) - S03E01 - Title 3x1.mkv" in library_files(
               "TV Shows"
             )
    end

    test "what TMDB answers replaces the catalogue; episodes with files stay" do
      imported!("TV Shows", "Dark.S01E01.mkv")
      show = Repo.get_by!(Show, tmdb_id: 70_523)

      shows = Cinema.FakeTMDB.shows()
      Process.put(:fake_tmdb_shows, put_in(shows, [70_523, "seasons", 1], 0))

      assert {:ok, _} = Cinema.Import.Shows.refresh_seasons(show, [1])

      numbers =
        Repo.all(
          from e in Cinema.Catalog.Episode,
            where: e.show_id == ^show.id and e.season_number == 1,
            select: e.episode_number
        )

      assert numbers == [1]
    end
  end

  describe "an anthology's season listed on TMDB as a show of its own" do
    @terror "The Terror (2018) {tmdb-75191}"

    test "becomes that season of the show, named after the entry, and stays on refresh" do
      drop("TV Shows", [
        {"#{@terror}/The.Terror.S03E01.mkv", :video},
        {"#{@terror}/The.Terror.S03E02.mkv", :video}
      ])

      item = import!("TV Shows", @terror)
      assert item.status == "needs_match"
      assert Enum.all?(item.files, &(&1["not_listed"] and &1["season"] == 3))

      library = library("TV Shows")
      assert {:ok, %Show{kind: "anthology"}} = Import.set_show_kind(library, 75_191, "anthology")
      paths = Enum.map(item.files, & &1["path"])

      assert {:ok, _} =
               Import.set_season_source(library, 75_191, 3, 245_703, 1, [{item, paths}])

      item = Run.run(Import.get!(item.id))
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))

      assert library_files("TV Shows") == [
               "#{@terror}/Season 03/The Terror (2018) - S03E01 - Title 1x1.mkv",
               "#{@terror}/Season 03/The Terror (2018) - S03E02.mkv"
             ]

      show = Repo.get_by!(Show, tmdb_id: 75_191)
      season = Repo.get_by!(Cinema.Catalog.Season, show_id: show.id, season_number: 3)
      assert season.name == "Devil in Silver"

      episode = Cinema.Catalog.episode(show.id, 3, 1)
      assert episode.still_path == "/s245703-1-1.jpg"

      # Its own seasons are still read from the show.
      assert Cinema.Catalog.episode(show.id, 1, 1).still_path == "/s75191-1-1.jpg"

      # The entry's episode details and images are fetched along with the show's.
      assert Repo.exists?(
               from j in Oban.Job,
                 where:
                   j.worker == "Cinema.Import.EpisodeDetails" and
                     fragment("json_extract(?, '$.tmdb_id')", j.args) == 245_703
             )

      # Subtitles for it are searched for under the entry.
      assert Cinema.Catalog.SeasonSource.target(show, 3) == {245_703, 1}
      assert Cinema.Catalog.SeasonSource.target(show, 1) == {75_191, 1}

      assert {:ok, _} = Cinema.Catalog.Manage.refresh(show)

      assert Repo.get_by!(Cinema.Catalog.Season, show_id: show.id, season_number: 3).name ==
               "Devil in Silver"

      assert Cinema.Catalog.episode(show.id, 3, 2).name == "Episode 2"
    end

    test "the season's name drops the show's own name" do
      alias Cinema.Catalog.SeasonSource

      assert SeasonSource.season_name("The Terror", "The Terror: Devil in Silver") ==
               "Devil in Silver"

      assert SeasonSource.season_name("The Terror", "The Terror – Infamy") == "Infamy"
      assert SeasonSource.season_name("The Terror", "Devil in Silver") == "Devil in Silver"
      assert SeasonSource.season_name("The Terror", "The Terror") == "The Terror"
    end
  end

  describe "marking a video as an extra" do
    test "a bonus video in a season folder joins that season's extras, with its subtitle" do
      drop("TV Shows", [
        {"Dark (2017)/Season 1/Dark.S01E01.mkv", :video},
        {"Dark (2017)/Season 1/Dark Extras 1 - Series 1 DVD-RIP x264 S4L.mkv", :video},
        {"Dark (2017)/Season 1/Dark Extras 1 - Series 1 DVD-RIP x264 S4L.en.srt", @srt}
      ])

      item = import!("TV Shows", "Dark (2017)")
      assert item.status == "needs_match"

      path = "Dark (2017)/Season 1/Dark Extras 1 - Series 1 DVD-RIP x264 S4L.mkv"
      assert %{"status" => "unmatched", "tmdb_id" => 70_523} = file_row(item, path)

      {:ok, item} =
        Import.choose(Import.get!(item.id), path, %{
          "tmdb_id" => "70523",
          "extra" => "other",
          "title" => "Extras 1 - Series 1",
          "season" => "1"
        })

      item = Run.run(item)
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))

      assert library_files("TV Shows") == [
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.mkv",
               "Dark (2017) {tmdb-70523}/Season 01/Other/Extras 1 - Series 1.en.srt",
               "Dark (2017) {tmdb-70523}/Season 01/Other/Extras 1 - Series 1.mkv"
             ]

      extra = Repo.get_by!(MediaFile, role: "extra")
      assert %{season_number: 1, extra_kind: "other", title: "Extras 1 - Series 1"} = extra
      assert [%{language: "en"}] = Repo.all(from s in SubtitleFile, where: s.file_id == ^extra.id)
    end

    test "Season 0 is Season 00, even when the release is only the extra" do
      drop("TV Shows", [{"Dark (2017)/Season 0/Beyond the Book - Season Two.mkv", :video}])
      item = import!("TV Shows", "Dark (2017)")
      assert item.status == "needs_match"

      {:ok, item} =
        Import.choose(
          Import.get!(item.id),
          "Dark (2017)/Season 0/Beyond the Book - Season Two.mkv",
          %{
            "tmdb_id" => 70_523,
            "extra" => "featurette",
            "title" => "Beyond the Book: Season Two",
            "season" => "0"
          }
        )

      assert %{status: "done"} = Run.run(item)

      assert library_files("TV Shows") == [
               "Dark (2017) {tmdb-70523}/Season 00/Featurettes/Beyond the Book - Season Two.mkv"
             ]
    end

    test "an extra matched with a missing special becomes that episode, with its subtitle" do
      drop("TV Shows", [
        {"Dark (2017)/Season 0/Beyond the Book - Season Two.mkv", :video},
        {"Dark (2017)/Season 0/Beyond the Book - Season Two.en.srt", @srt}
      ])

      item = import!("TV Shows", "Dark (2017)")

      {:ok, item} =
        Import.choose(
          Import.get!(item.id),
          "Dark (2017)/Season 0/Beyond the Book - Season Two.mkv",
          %{
            "tmdb_id" => 70_523,
            "extra" => "featurette",
            "title" => "Beyond the Book",
            "season" => "0"
          }
        )

      assert %{status: "done"} = Run.run(item)
      show = Repo.get_by!(Show, tmdb_id: 70_523)
      extra = Repo.get_by!(MediaFile, role: "extra")
      special = Cinema.Catalog.episode(show.id, 0, 1)

      assert {:ok, file} = Cinema.Catalog.Manage.extra_to_episode(extra, special)

      assert library_files("TV Shows") == [
               "Dark (2017) {tmdb-70523}/Season 00/Dark (2017) - S00E01 - Title 0x1.en.srt",
               "Dark (2017) {tmdb-70523}/Season 00/Dark (2017) - S00E01 - Title 0x1.mkv"
             ]

      assert %{role: "episode", season_number: 0, extra_kind: nil, title: nil} = file
      assert [%{id: id}] = Repo.preload(file, :episodes, force: true).episodes
      assert id == special.id
      assert [%{language: "en"}] = Repo.all(from s in SubtitleFile, where: s.file_id == ^file.id)
      assert Cinema.Catalog.show_extras(show) == []
    end

    test "only an extra of the same show becomes one of its episodes" do
      drop("TV Shows", [
        {"Dark (2017)/Dark.S01E01.mkv", :video},
        {"Dark (2017)/Featurettes/Making Of.mkv", :video}
      ])

      assert %{status: "done"} = import!("TV Shows", "Dark (2017)")
      imported!("TV Shows", "Attack.on.Titan.S01E01.mkv")

      dark = Repo.get_by!(Show, tmdb_id: 70_523)
      titan = Repo.get_by!(Show, tmdb_id: 1429)
      extra = Repo.get_by!(MediaFile, role: "extra")
      episode = Repo.get_by!(MediaFile, role: "episode", show_id: dark.id)

      assert {:error, _} =
               Cinema.Catalog.Manage.extra_to_episode(
                 extra,
                 Cinema.Catalog.episode(titan.id, 1, 2)
               )

      assert {:error, _} =
               Cinema.Catalog.Manage.extra_to_episode(
                 episode,
                 Cinema.Catalog.episode(dark.id, 1, 2)
               )

      assert Repo.reload!(extra).role == "extra"
    end

    test "an unknown kind isn't stored as a choice" do
      drop("Movies", [{"Heat.mkv", :video}])
      item = import!("Movies", "Heat.mkv")

      {:ok, item} =
        Import.choose(Import.get!(item.id), "Heat.mkv", %{"tmdb_id" => 949, "extra" => "bogus"})

      assert item.manual["Heat.mkv"] == %{"tmdb_id" => 949}
    end
  end

  describe "subtitles" do
    test "pair by folder (Subs/<video>/), numbered when a language repeats" do
      drop("TV Shows", [
        {"Dark.S01.1080p/Dark.S01E01.1080p.mkv", :video},
        {"Dark.S01.1080p/Dark.S01E02.1080p.mkv", :video},
        {"Dark.S01.1080p/Subs/Dark.S01E01.1080p/2_English.srt", @srt},
        {"Dark.S01.1080p/Subs/Dark.S01E01.1080p/3_English.srt", @srt},
        {"Dark.S01.1080p/Subs/Dark.S01E02.1080p/2_English.srt", @srt},
        {"Dark.S01.1080p/Subs/dark 1x02 spanish.srt", @srt}
      ])

      item = import!("TV Shows", "Dark.S01.1080p")
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))

      assert library_files("TV Shows") == [
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.en.2.srt",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.en.srt",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.mkv",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02.en.srt",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02.es.srt",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02.mkv"
             ]

      assert trash_files() == []
    end

    test "one that can't be told is asked about, never thrown away" do
      drop("TV Shows", [
        {"Dark.S01.pack/Dark.S01E01.mkv", :video},
        {"Dark.S01.pack/Dark.S01E02.mkv", :video},
        {"Dark.S01.pack/English.srt", @srt},
        {"Dark.S01.pack/notes.nfo", "x"}
      ])

      item = import!("TV Shows", "Dark.S01.pack")
      assert item.status == "needs_match"

      assert %{
               "type" => "subtitle",
               "status" => "unpaired",
               "language" => "en",
               "suggestions" => s
             } =
               file_row(item, "Dark.S01.pack/English.srt")

      assert s |> Enum.map(& &1["path"]) |> Enum.sort() ==
               ["Dark.S01.pack/Dark.S01E01.mkv", "Dark.S01.pack/Dark.S01E02.mkv"]

      assert library_files("TV Shows") == []

      {:ok, item} =
        Import.choose_subtitle(Import.get!(item.id), "Dark.S01.pack/English.srt", %{
          "video" => "Dark.S01.pack/Dark.S01E02.mkv"
        })

      assert %{status: "done"} = Run.run(item)

      assert "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02.en.srt" in library_files(
               "TV Shows"
             )

      assert trash_files() == ["notes.nfo"]
    end

    test "the same episode's code pairs them, ranking it first when asked" do
      drop("TV Shows", [
        {"Dark.S01.pack/Dark.S01E01.mkv", :video},
        {"Dark.S01.pack/Dark.S01E02.mkv", :video},
        {"Dark.S01.pack/Dark.S01E01.mkv.extra", "x"},
        {"Dark.S01.pack/Subtitles/E02/S01E02.English.srt", @srt}
      ])

      assert %{status: "done"} = import!("TV Shows", "Dark.S01.pack")

      assert "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02.en.srt" in library_files(
               "TV Shows"
             )
    end

    test "a release of subtitles alone joins the episode's file in the library" do
      imported!("TV Shows", "Dark.S01E01.mkv")
      drop("TV Shows", [{"Dark.S01E01.WEB.en.srt", @srt}])

      assert %{status: "done"} = import!("TV Shows", "Dark.S01E01.WEB.en.srt")

      assert library_files("TV Shows") == [
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.en.srt",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.mkv"
             ]
    end

    test "a lone subtitle that points nowhere lists the show's files to pick from" do
      imported!("TV Shows", "Dark.S01E01.mkv")
      drop("TV Shows", [{"Dark.S01E05.en.srt", @srt}])

      item = import!("TV Shows", "Dark.S01E05.en.srt")
      assert item.status == "needs_match"
      assert [%{"status" => "unpaired", "library" => [%{"file_id" => id}]}] = item.files

      {:ok, item} =
        Import.choose_subtitle(Import.get!(item.id), "Dark.S01E05.en.srt", %{"file_id" => "#{id}"})

      assert %{status: "done"} = Run.run(item)

      assert "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E01 - Title 1x1.en.srt" in library_files(
               "TV Shows"
             )
    end
  end

  describe "matching" do
    test "an ambiguous name waits for a choice, then imports" do
      drop("Movies", [{"Heat.mkv", :video}])
      item = import!("Movies", "Heat.mkv")

      assert item.status == "needs_match"
      assert [%{"status" => "unmatched", "candidates" => candidates}] = item.files
      assert candidates |> Enum.map(& &1["tmdb_id"]) |> Enum.sort() == [949, 11_111]
      assert File.exists?(Path.join(Libraries.inbox(library("Movies")), "Heat.mkv"))

      {:ok, item} = Import.choose(Import.get!(item.id), "Heat.mkv", %{"tmdb_id" => 11_111})
      assert %{status: "done"} = Run.run(item)
      assert library_files("Movies") == ["Heat (1972) {tmdb-11111}/Heat (1972).mkv"]
    end

    test "a video unmatched by hand waits for its title, even with a {tmdb-N} tag" do
      drop("Movies", [{"whatever {tmdb-348}.mkv", :video}])
      item = enqueued("Movies", "whatever {tmdb-348}.mkv")
      _ = tmdb_requests()

      {:ok, item} = Import.unmatch(item, ["whatever {tmdb-348}.mkv"])
      item = Run.run(item)

      assert item.status == "needs_match"
      assert [%{"status" => "unmatched", "reason" => reason} = file] = item.files
      assert reason == "Unmatched by hand. Pick its title."
      refute file["tmdb_id"]
      assert tmdb_requests() == []

      # Trying again keeps it unmatched; picking its title imports it.
      {:ok, item} = Import.retry(Import.get!(item.id))
      assert %{status: "needs_match"} = Run.run(item)

      {:ok, item} =
        Import.choose(Import.get!(item.id), "whatever {tmdb-348}.mkv", %{"tmdb_id" => 949})

      assert item.manual == %{"whatever {tmdb-348}.mkv" => %{"tmdb_id" => 949}}
      assert %{status: "done"} = Run.run(item)
      assert library_files("Movies") == ["Heat (1995) {tmdb-949}/Heat (1995).mkv"]
    end

    test "an episode unmatched by hand keeps its show and season; its episode is picked again" do
      drop("TV Shows", [
        {"Dark.S01/Dark.S01E01.mkv", :video},
        {"Dark.S01/Dark.S01E02.mkv", :video},
        {"Dark.S01/Dark.S01E09.mkv", :video}
      ])

      # E09 isn't listed, so the release is held with the others matched.
      item = import!("TV Shows", "Dark.S01")
      assert item.status == "needs_match"
      assert %{"status" => "matched"} = file_row(item, "Dark.S01/Dark.S01E02.mkv")

      {:ok, item} = Import.unmatch(Import.get!(item.id), ["Dark.S01/Dark.S01E02.mkv"])
      item = Run.run(item)

      assert item.status == "needs_match"

      # The others are shown with their episodes, not their file names.
      assert %{"status" => "matched", "episode_label" => "S01E01 · Title 1x1"} =
               file_row(item, "Dark.S01/Dark.S01E01.mkv")

      assert %{
               "status" => "unmatched",
               "tmdb_id" => 70_523,
               "season" => 1,
               "reason" => "Unmatched by hand. Pick its episode."
             } = file_row(item, "Dark.S01/Dark.S01E02.mkv")

      {:ok, item} =
        Import.choose(Import.get!(item.id), "Dark.S01/Dark.S01E02.mkv", %{
          "tmdb_id" => "70523",
          "season" => "1",
          "episodes" => "2"
        })

      # Matched again while E09 still waits, it takes its episode's title.
      item = Run.run(item)
      assert item.status == "needs_match"

      assert %{"status" => "matched", "episode_label" => "S01E02 · Episode 2"} =
               file_row(item, "Dark.S01/Dark.S01E02.mkv")

      item = Import.get!(item.id)

      {:ok, item} =
        Import.choose(item, "Dark.S01/Dark.S01E09.mkv", %{
          "tmdb_id" => "70523",
          "season" => "1",
          "episodes" => "3"
        })

      assert %{status: "done"} = Run.run(item)
      assert length(library_files("TV Shows")) == 3
    end

    test "a {tmdb-N} tag is used without searching" do
      drop("Movies", [{"whatever {tmdb-348}.mkv", :video}])
      assert %{status: "done"} = import!("Movies", "whatever {tmdb-348}.mkv")
      refute Enum.any?(tmdb_requests(), &String.contains?(&1, "search"))
    end

    test "without a token nothing is matched and the release stays" do
      config = Application.get_env(:cinema, Cinema.Metadata.TMDB)
      env_token = System.get_env("TMDB_TOKEN")
      Application.put_env(:cinema, Cinema.Metadata.TMDB, Keyword.delete(config, :token))
      System.delete_env("TMDB_TOKEN")

      on_exit(fn ->
        Application.put_env(:cinema, Cinema.Metadata.TMDB, config)
        if env_token, do: System.put_env("TMDB_TOKEN", env_token)
      end)

      drop("Movies", [{"Alien.1979.mkv", :video}])
      item = import!("Movies", "Alien.1979.mkv")
      assert item.status == "failed"
      assert item.message =~ "TMDB_TOKEN"
      assert File.exists?(Path.join(Libraries.inbox(library("Movies")), "Alien.1979.mkv"))
    end

    test "a release without videos is reported, not imported" do
      drop("Movies", [{"Stuff/readme.txt", "hi"}])
      item = import!("Movies", "Stuff")
      assert item.status == "failed"
      assert item.message =~ "no video"
    end
  end

  describe "the title stored inside a video" do
    test "names the special a file name doesn't" do
      drop("TV Shows", [{"Kojak (1973)/Season 0/bonus1.mkv", {:titled, "The Price of Justice"}}])
      item = import!("TV Shows", "Kojak (1973)")
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))

      assert library_files("TV Shows") == [
               "Kojak (1973) {tmdb-90100}/Season 00/Kojak (1973) - S00E02 - Kojak - The Price of Justice.mkv"
             ]
    end

    test "gives the episode code a file name lacks" do
      drop("TV Shows", [
        {"Dark (2017)/Season 1/disc.mkv", {:titled, "Dark - S01E03 - Past and Present"}}
      ])

      item = import!("TV Shows", "Dark (2017)")
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))
      assert [path] = library_files("TV Shows")
      assert path =~ "Season 01/Dark (2017) - S01E03"
    end

    test "never overrides what the file name says" do
      drop("TV Shows", [
        {"Kojak (1973)/Season 0/Movie - Kojak 1989 (Ariana).mkv",
         {:titled, "Kojak - S00E02 - The Price of Justice"}}
      ])

      assert %{status: "done"} = import!("TV Shows", "Kojak (1973)")

      assert library_files("TV Shows") == [
               "Kojak (1973) {tmdb-90100}/Season 00/Kojak (1973) - S00E03 - Kojak - Ariana.mkv"
             ]
    end

    test "finds the movie a disc rip's file name doesn't" do
      drop("Movies", [{"title_t00.mkv", {:titled, "Heat (1995)"}}])
      item = import!("Movies", "title_t00.mkv")
      assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))
      assert library_files("Movies") == ["Heat (1995) {tmdb-949}/Heat (1995).mkv"]
    end

    test "is shown when the video waits for a match" do
      drop("TV Shows", [
        {"Kojak (1973)/Specials/Movie - Kojak 1990 (None So Blind).mkv", {:titled, "KOJAK_D3"}}
      ])

      item = import!("TV Shows", "Kojak (1973)")
      assert item.status == "needs_match"
      assert [%{"status" => "unmatched", "embedded_title" => "KOJAK_D3"}] = item.files
    end

    test "names an extra" do
      drop("Movies", [
        {"Heat.1995.1080p/heat.mkv", :video},
        {"Heat.1995.1080p/Featurettes/t01.mkv", {:titled, "Heat - Making Of"}}
      ])

      assert %{status: "done"} = import!("Movies", "Heat.1995.1080p")

      assert library_files("Movies") == [
               "Heat (1995) {tmdb-949}/Featurettes/Making Of.mkv",
               "Heat (1995) {tmdb-949}/Heat (1995).mkv"
             ]
    end
  end

  describe "an exact copy of a library file" do
    setup do
      drop("Movies", [{"Heat.1995.mkv", :video}])
      %{status: "done"} = import!("Movies", "Heat.1995.mkv")
      drop("Movies", [{"Heat.1995.Copy/Heat.1995.mkv", :video}])
      item = import!("Movies", "Heat.1995.Copy")
      assert item.status == "duplicate"
      assert [%{"status" => "duplicate", "existing" => [_]}] = item.files
      %{item: Import.get!(item.id)}
    end

    test "keep both: the new one is a labelled version", %{item: item} do
      {:ok, item} = Import.decide(item, "keep_both")
      assert %{status: "done"} = Run.run(item)

      assert library_files("Movies") == [
               "Heat (1995) {tmdb-949}/Heat (1995) - SD.mkv",
               "Heat (1995) {tmdb-949}/Heat (1995).mkv"
             ]
    end

    test "replace: the old one goes to the trash", %{item: item} do
      {:ok, item} = Import.decide(item, "replace")
      assert %{status: "done"} = Run.run(item)
      assert library_files("Movies") == ["Heat (1995) {tmdb-949}/Heat (1995).mkv"]
      assert trash_files() == ["Heat (1995).mkv"]

      assert [%{original_path: "Inbox/Movies/Heat.1995.Copy/Heat.1995.mkv"}] =
               Repo.all(from f in MediaFile, where: f.role == "movie")
    end

    test "discard: the new release goes to the trash", %{item: item} do
      {:ok, item} = Import.decide(item, "discard")
      assert %{status: "discarded"} = Run.run(item)
      assert trash_files() == ["Heat.1995.mkv"]
      assert [_] = Repo.all(from f in MediaFile, where: f.role == "movie")
    end
  end

  describe "another file of a movie the library has" do
    setup do
      drop("Movies", [{"Heat.1995.mkv", :video}])
      %{status: "done"} = import!("Movies", "Heat.1995.mkv")
      drop("Movies", [{"Heat.1995.2160p/Heat.1995.2160p.mkv", :hd}])
      item = import!("Movies", "Heat.1995.2160p")
      assert item.status == "needs_match"
      old = Repo.get_by!(MediaFile, role: "movie")

      assert [
               %{
                 "status" => "conflict",
                 "reason" => "Heat (1995) already has another file.",
                 "conflicts" => [%{"ref" => ref, "in" => "library", "parts" => 1}]
               }
             ] = item.files

      assert ref == "file:#{old.id}"
      %{item: Import.get!(item.id), old: old}
    end

    test "is another quality, labelled by its resolution", %{item: item} do
      {:ok, item} = choose(item, "Heat.1995.2160p/Heat.1995.2160p.mkv", %{"as" => "quality"})
      assert %{status: "done"} = Run.run(item)

      assert library_files("Movies") == [
               "Heat (1995) {tmdb-949}/Heat (1995) - 1080p.mkv",
               "Heat (1995) {tmdb-949}/Heat (1995).mkv"
             ]
    end

    test "is an alternate version, named", %{item: item} do
      {:ok, item} =
        choose(item, "Heat.1995.2160p/Heat.1995.2160p.mkv", %{
          "as" => "alternate",
          "edition" => "Director's Cut"
        })

      assert %{status: "done"} = Run.run(item)

      assert library_files("Movies") == [
               "Heat (1995) {tmdb-949}/Heat (1995) - Director's Cut.mkv",
               "Heat (1995) {tmdb-949}/Heat (1995).mkv"
             ]

      assert %{edition: "Director's Cut"} = Repo.get_by!(MediaFile, width: 1920)

      # It plays when it's picked; the version without an edition is first.
      movie = Repo.get_by!(Movie, tmdb_id: 949)
      assert [%{edition: nil}, %{edition: "Director's Cut"}] = Catalog.movie_files(movie).versions
    end

    test "is the second part; the old file becomes the first", %{item: item, old: old} do
      {:ok, item} = choose(item, "Heat.1995.2160p/Heat.1995.2160p.mkv", %{"as" => "part"})
      assert %{status: "done"} = Run.run(item)

      assert library_files("Movies") == [
               "Heat (1995) {tmdb-949}/Heat (1995) - part1.mkv",
               "Heat (1995) {tmdb-949}/Heat (1995) - part2.mkv"
             ]

      movie = Repo.get_by!(Movie, tmdb_id: 949)
      assert [%{id: id, parts: [p1, p2]}] = Catalog.movie_files(movie).versions
      assert {id, p1.id, p1.part_number, p2.part_number} == {old.id, old.id, 1, 2}
      assert p1.part_group == old.id and p2.part_group == old.id
    end

    test "can go before the old file", %{item: item} do
      {:ok, item} =
        choose(item, "Heat.1995.2160p/Heat.1995.2160p.mkv", %{"as" => "part", "part" => "1"})

      assert %{status: "done"} = Run.run(item)

      assert %{part_number: 1, width: 1920} =
               Repo.get_by!(MediaFile, path: "Heat (1995) {tmdb-949}/Heat (1995) - part1.mkv")

      assert %{part_number: 2, width: 320} =
               Repo.get_by!(MediaFile, path: "Heat (1995) {tmdb-949}/Heat (1995) - part2.mkv")
    end

    test "replaces the old one, whose subtitles follow it", %{item: item, old: old} do
      sub =
        Path.join(Libraries.dir(library("Movies")), "Heat (1995) {tmdb-949}/Heat (1995).en.srt")

      File.write!(sub, @srt)

      Repo.insert!(%SubtitleFile{
        file_id: old.id,
        path: "Heat (1995) {tmdb-949}/Heat (1995).en.srt",
        language: "en",
        source: "release"
      })

      {:ok, item} = choose(item, "Heat.1995.2160p/Heat.1995.2160p.mkv", %{"as" => "replace"})
      assert %{status: "done"} = Run.run(item)

      assert library_files("Movies") == [
               "Heat (1995) {tmdb-949}/Heat (1995).en.srt",
               "Heat (1995) {tmdb-949}/Heat (1995).mkv"
             ]

      assert trash_files() == ["Heat (1995).mkv"]
      new = Repo.get_by!(MediaFile, role: "movie")
      assert new.width == 1920
      assert [%{language: "en"}] = Repo.all(from s in SubtitleFile, where: s.file_id == ^new.id)
    end
  end

  describe "parts of an episode" do
    setup do
      imported!("TV Shows", "Dark.S01E01.mkv")
      :ok
    end

    test "any number of files join the library's episode as its parts" do
      drop("TV Shows", [{"Dark.S01E01.B.mkv", :hd}])
      item = import!("TV Shows", "Dark.S01E01.B.mkv")
      assert [%{"status" => "conflict", "episodes" => [1], "season" => 1}] = item.files
      {:ok, item} = choose(Import.get!(item.id), "Dark.S01E01.B.mkv", %{"as" => "part"})
      assert %{status: "done"} = Run.run(item)

      drop("TV Shows", [{"Dark.S01E01.C.mkv", {:titled, "C"}}])
      item = import!("TV Shows", "Dark.S01E01.C.mkv")
      assert [%{"conflicts" => [%{"parts" => 2}]}] = item.files
      {:ok, item} = choose(Import.get!(item.id), "Dark.S01E01.C.mkv", %{"as" => "part"})
      assert %{status: "done"} = Run.run(item)

      season = "Dark (2017) {tmdb-70523}/Season 01/"

      assert library_files("TV Shows") == [
               season <> "Dark (2017) - S01E01 - Title 1x1 - part1.mkv",
               season <> "Dark (2017) - S01E01 - Title 1x1 - part2.mkv",
               season <> "Dark (2017) - S01E01 - Title 1x1 - part3.mkv"
             ]

      show = Repo.get_by!(Show, tmdb_id: 70_523)
      [{_episode, [version]}] = Map.to_list(Catalog.episode_versions(show))
      assert Enum.map(version.parts, & &1.part_number) == [1, 2, 3]
    end

    test "two files of one release with one number: the second asks" do
      drop("TV Shows", [
        {"Dark.S01/Dark.S01E02.a.mkv", :video},
        {"Dark.S01/Dark.S01E02.b.mkv", :hd}
      ])

      item = import!("TV Shows", "Dark.S01")
      assert item.status == "needs_match"

      assert [
               %{"path" => "Dark.S01/Dark.S01E02.a.mkv", "status" => "matched"},
               %{
                 "path" => "Dark.S01/Dark.S01E02.b.mkv",
                 "status" => "conflict",
                 "conflicts" => [
                   %{"ref" => "video:Dark.S01/Dark.S01E02.a.mkv", "in" => "release"}
                 ]
               }
             ] = Enum.sort_by(item.files, & &1["path"])

      {:ok, item} =
        choose(Import.get!(item.id), "Dark.S01/Dark.S01E02.b.mkv", %{
          "as" => "part",
          "of" => "video:Dark.S01/Dark.S01E02.a.mkv"
        })

      assert %{status: "done"} = Run.run(item)

      assert library_files("TV Shows") |> Enum.filter(&(&1 =~ "S01E02")) == [
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02 - part1.mkv",
               "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02 - part2.mkv"
             ]

      [a, b] = Repo.all(from f in MediaFile, where: like(f.path, "%S01E02%"), order_by: f.path)
      assert a.part_group == a.id and b.part_group == a.id
    end

    test "files named as parts are its parts, without a question" do
      drop("TV Shows", [
        {"Dark.S01/Dark.S01E03.pt2.mkv", :hd},
        {"Dark.S01/Dark.S01E03.pt1.mkv", :video}
      ])

      assert %{status: "done"} = import!("TV Shows", "Dark.S01")

      assert [%{part_number: 1, width: 320}, %{part_number: 2, width: 1920}] =
               Repo.all(from f in MediaFile, where: like(f.path, "%S01E03%"), order_by: f.path)
    end
  end

  test "a file not on TMDB is numbered by hand as an episode TMDB lists" do
    drop("TV Shows", [{"Dark.S01E09.mkv", :video}])
    item = import!("TV Shows", "Dark.S01E09.mkv")
    assert [%{"not_listed" => true}] = item.files

    {:ok, item} =
      choose(Import.get!(item.id), "Dark.S01E09.mkv", %{"season" => "2", "episodes" => ["1"]})

    assert %{status: "done"} = Run.run(item)
    assert [path] = library_files("TV Shows")
    assert path =~ "Season 02/Dark (2017) - S02E01"
  end

  # A choice made in the Edit popup: the title the video is matched to,
  # with what's asked.
  defp choose(item, path, choice) do
    file = file_row(item, path)
    Import.choose(item, path, Map.merge(%{"tmdb_id" => to_string(file["tmdb_id"])}, choice))
  end

  describe "stored metadata first" do
    test "a second import of a known title asks TMDB nothing" do
      drop("Movies", [{"Alien.1979.mkv", :video}])
      %{status: "done"} = import!("Movies", "Alien.1979.mkv")
      assert tmdb_requests() != []

      drop("Movies", [{"Alien (1979)/alien.mkv", :video}])
      assert %{status: "duplicate"} = import!("Movies", "Alien (1979)")
      assert tmdb_requests() == []
    end

    test "every lookup is stored, and only force asks again" do
      assert {:ok, %{"title" => "Alien"}} = Cinema.TMDB.movie(348)
      assert [_] = tmdb_requests()
      assert {:ok, %{"title" => "Alien"}} = Cinema.TMDB.movie(348)
      assert tmdb_requests() == []
      assert {:ok, _} = Cinema.TMDB.movie(348, force: true)
      assert [_] = tmdb_requests()
    end

    test "a missing title is remembered too" do
      assert {:error, :not_found} = Cinema.TMDB.movie(1)
      assert {:error, :not_found} = Cinema.TMDB.movie(1)
      assert [_] = tmdb_requests()
    end
  end

  test "images are read from stored responses and downloaded once" do
    drop("Movies", [{"Alien.1979.mkv", :video}])
    %{status: "done"} = import!("Movies", "Alien.1979.mkv")
    _ = tmdb_requests()

    assert :ok = perform_images("movie", 348, "primary")
    assert File.exists?(Cinema.Metadata.image_path("/m348.jpg", "w342"))
    assert File.exists?(Cinema.Metadata.image_path("/p348.jpg", "w185"))
    requests = tmdb_requests()
    refute Enum.any?(requests, &String.starts_with?(&1, "/3/"))

    assert :ok = perform_images("movie", 348, "all")
    assert File.exists?(Cinema.Metadata.image_path("/m348-de.jpg", "original"))

    assert :ok = perform_images("movie", 348, "all")
    assert tmdb_requests() |> Enum.filter(&String.starts_with?(&1, "/original")) == []
  end

  defp perform_images(type, id, scope),
    do:
      Cinema.Images.perform(%Oban.Job{args: %{"type" => type, "tmdb_id" => id, "scope" => scope}})

  test "the scanner's bookkeeping: known releases and vanished ones" do
    movies = library("Movies")
    drop("Movies", [{"Alien.1979.mkv", :video}])
    {:ok, item} = Import.enqueue_release(movies, "Alien.1979.mkv", "fp1")
    assert Import.known?(movies, "Alien.1979.mkv", "anything")

    Repo.update!(Ecto.Changeset.change(item, status: "needs_match"))
    assert Import.known?(movies, "Alien.1979.mkv", "fp1")
    refute Import.known?(movies, "Alien.1979.mkv", "fp2")

    Import.forget_missing(MapSet.new())
    assert %{status: "discarded"} = Repo.get!(Item, item.id)
  end
end
