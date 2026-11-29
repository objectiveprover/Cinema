defmodule Cinema.CatalogTest do
  use Cinema.DataCase

  import Cinema.LibraryFixtures
  alias Cinema.{Catalog, Progress}
  alias Cinema.Catalog.{Manage, MediaFile, Movie, Show}

  setup_all do
    ensure_clips()
  end

  setup do
    fresh_media()

    for name <- ["Alien.1979.mkv", "Heat.1995.mkv", "The.Matrix.1999.mkv"],
        do: imported!("Movies", name)

    %{movies: library("Movies")}
  end

  defp titles(library, opts), do: library |> Catalog.browse(opts) |> Enum.map(& &1.title)

  test "browse sorts, filters by genre, searches and hides watched", %{movies: movies} do
    assert titles(movies, %{}) == ["Alien", "Heat", "The Matrix"]
    assert titles(movies, %{"sort" => "year"}) == ["The Matrix", "Heat", "Alien"]
    assert titles(movies, %{"sort" => "added"}) == ["The Matrix", "Heat", "Alien"]
    assert titles(movies, %{"genre" => "Action"}) == ["Heat", "The Matrix"]
    assert titles(movies, %{"q" => "matr"}) == ["The Matrix"]

    Progress.set_watched("movie", [Repo.get_by!(Movie, tmdb_id: 949).id], true)
    assert titles(movies, %{"unwatched" => "1"}) == ["Alien", "The Matrix"]

    assert Catalog.genres(movies) == ["Action", "Crime", "Horror"]
  end

  test "latest lists the newest first", %{movies: movies} do
    assert movies |> Catalog.latest(2) |> Enum.map(& &1.title) == ["The Matrix", "Heat"]
  end

  test "remove sends a movie's files to the trash", %{movies: movies} do
    alien = Repo.get_by!(Movie, tmdb_id: 348)
    Manage.remove_title(alien)

    assert titles(movies, %{}) == ["Heat", "The Matrix"]
    assert "Alien (1979).mkv" in trash_files()
    refute Enum.any?(library_files("Movies"), &String.starts_with?(&1, "Alien"))
  end

  test "fix match moves a movie's files to the right title and keeps its progress" do
    heat = Repo.get_by!(Movie, tmdb_id: 949)
    Progress.record("movie", heat.id, 600.0, 6000.0)

    assert {:ok, %Movie{tmdb_id: 11_111} = right} = Manage.fix_match(heat, 11_111)
    assert "Heat (1972) {tmdb-11111}/Heat (1972).mkv" in library_files("Movies")
    refute Enum.any?(library_files("Movies"), &String.starts_with?(&1, "Heat (1995)"))
    assert Repo.get(Movie, heat.id) == nil
    assert %{position: 600.0} = Progress.get("movie", right.id)

    assert [%MediaFile{path: "Heat (1972) {tmdb-11111}/Heat (1972).mkv"}] =
             Repo.all(from f in MediaFile, where: f.movie_id == ^right.id)
  end

  test "fix match of a show moves the files when every episode exists" do
    imported!("TV Shows", "Dark.S01E01.mkv")
    dark = Repo.get_by!(Show, tmdb_id: 70_523)

    assert {:ok, %Show{name: "Dark Matter"}} = Manage.fix_match(dark, 61_222)

    assert library_files("TV Shows") == [
             "Dark Matter (2015) {tmdb-61222}/Season 01/Dark Matter (2015) - S01E01 - Title 1x1.mkv"
           ]

    assert Repo.get(Show, dark.id) == nil
  end

  test "fix match of a show refuses when an episode has no counterpart" do
    imported!("TV Shows", "Dark.S01E03.mkv")
    dark = Repo.get_by!(Show, tmdb_id: 70_523)

    assert {:error, message} = Manage.fix_match(dark, 61_222)
    assert message =~ "S01E03"

    assert library_files("TV Shows") == [
             "Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E03 - Title 1x3.mkv"
           ]
  end

  describe "versions" do
    defp file(id, fields),
      do: struct(MediaFile, Map.merge(%{id: id, path: "f#{id}.mkv", height: 1080}, fields))

    test "a video's parts are one version, standing as its first part" do
      files = [
        file(3, %{part_group: 2, part_number: 2}),
        file(2, %{part_group: 2, part_number: 1}),
        file(5, %{height: 2160})
      ]

      assert [%{id: 5, parts: []}, %{id: 2, parts: [%{id: 2}, %{id: 3}]}] =
               Catalog.group_versions(files)
    end

    test "an alternate cut comes after the versions without an edition" do
      files = [file(1, %{height: 2160, edition: "Extended"}), file(2, %{height: 720})]
      assert [%{id: 2}, %{id: 1}] = Catalog.group_versions(files)
    end
  end
end
