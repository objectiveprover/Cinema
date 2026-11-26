defmodule Cinema.ImportTest do
  use Cinema.DataCase

  alias Cinema.{Import, Libraries}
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
               "Heat (1995) {tmdb-949}/Other/heat-sample.mkv"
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

    test "an episode TMDB doesn't list is held for the user" do
      drop("TV Shows", [{"Dark.S01E09.mkv", :video}])
      item = import!("TV Shows", "Dark.S01E09.mkv")
      assert item.status == "needs_match"
      assert [%{"status" => "unmatched", "reason" => reason}] = item.files
      assert reason =~ "S01E09"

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

  describe "duplicates" do
    setup do
      drop("Movies", [{"Heat.1995.mkv", :video}])
      %{status: "done"} = import!("Movies", "Heat.1995.mkv")
      drop("Movies", [{"Heat.1995.2160p/Heat.1995.2160p.mkv", :hd}])
      item = import!("Movies", "Heat.1995.2160p")
      assert item.status == "duplicate"
      assert [%{"status" => "duplicate", "existing" => [_]}] = item.files
      %{item: Import.get!(item.id)}
    end

    test "keep both: the new one is a labelled version", %{item: item} do
      {:ok, item} = Import.decide(item, "keep_both")
      assert %{status: "done"} = Run.run(item)

      assert library_files("Movies") == [
               "Heat (1995) {tmdb-949}/Heat (1995) - 1080p.mkv",
               "Heat (1995) {tmdb-949}/Heat (1995).mkv"
             ]
    end

    test "replace: the old one goes to the trash", %{item: item} do
      {:ok, item} = Import.decide(item, "replace")
      assert %{status: "done"} = Run.run(item)
      assert library_files("Movies") == ["Heat (1995) {tmdb-949}/Heat (1995).mkv"]
      assert trash_files() == ["Heat (1995).mkv"]
      assert [%{width: 1920}] = Repo.all(from f in MediaFile, where: f.role == "movie")
    end

    test "discard: the new release goes to the trash", %{item: item} do
      {:ok, item} = Import.decide(item, "discard")
      assert %{status: "discarded"} = Run.run(item)
      assert trash_files() == ["Heat.1995.2160p.mkv"]
      assert [%{width: 320}] = Repo.all(from f in MediaFile, where: f.role == "movie")
    end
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
