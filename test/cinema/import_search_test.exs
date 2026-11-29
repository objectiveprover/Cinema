defmodule Cinema.ImportSearchTest do
  use Cinema.DataCase

  alias Cinema.{Import, Libraries, TMDB}
  alias Cinema.Catalog.Movie

  import Cinema.LibraryFixtures

  setup_all do
    ensure_clips()
  end

  setup :fresh_media

  defp tmdb_requests do
    receive do
      {:tmdb_request, path, params} -> [{path, params} | tmdb_requests()]
    after
      0 -> []
    end
  end

  defp ids({:ok, candidates}), do: Enum.map(candidates, & &1.tmdb_id)

  test "a stored search that found nothing is asked again when typed; the import's own isn't" do
    # TMDB once answered with nothing (an outage, a title added since).
    Req.Test.stub(Cinema.Metadata.TMDB, &Req.Test.json(&1, %{"page" => 1, "results" => []}))
    assert {:ok, %{"results" => []}} = TMDB.search_movie("Alien", nil)
    Req.Test.stub(Cinema.Metadata.TMDB, &Cinema.FakeTMDB.call/1)
    Process.put(:fake_tmdb_notify, true)

    assert {:ok, []} = Import.tmdb_search("movies", "Alien", nil)
    assert tmdb_requests() == []

    assert ids(Import.search("movies", "Alien", nil)) == [348]
    assert [{"/3/search/movie", _}] = tmdb_requests()

    # The new answer replaced the stored one.
    assert {:ok, [%{"id" => 348}]} = Import.tmdb_search("movies", "Alien", nil)
    assert tmdb_requests() == []
  end

  test "a typed year that hides everything is dropped, and still ranks when it matches" do
    assert Enum.sort(ids(Import.search("movies", "Heat", "2003"))) == [949, 11_111]
    assert ids(Import.search("movies", "Heat", "1972")) == [11_111]
    assert ids(Import.search("movies", "Heat", 1995)) == [949]
  end

  test "only a plausible year is sent" do
    Process.put(:fake_tmdb_notify, true)

    for year <- ["06", " ", "19x5", "3000", nil] do
      Import.search("movies", "Heat", year)
    end

    assert tmdb_requests() |> Enum.map(fn {_, params} -> params["year"] end) |> Enum.uniq() ==
             [nil]
  end

  test "a movie dropped into a TV library's inbox is moved to a movies library and imported there" do
    drop("TV Shows", [{"Alien (1979)/Alien.mkv", :video}])
    item = import!("TV Shows", "Alien (1979)")
    assert item.status == "needs_match"

    movies = library("Movies")
    assert {:ok, moved} = Import.move_to_library(item, movies)

    assert %{status: "discarded", message: "Moved to the Movies inbox."} = Import.get!(item.id)
    refute File.exists?(Path.join(Libraries.inbox(library("TV Shows")), "Alien (1979)"))
    assert moved.library_id == movies.id and moved.status == "waiting"

    assert %{status: "done"} = Cinema.Import.Run.run(moved)
    assert Repo.get_by(Movie, tmdb_id: 348)
  end

  test "a release that isn't waiting for the user, or is already there, isn't moved" do
    drop("TV Shows", [{"Alien (1979)/Alien.mkv", :video}])
    item = import!("TV Shows", "Alien (1979)")

    assert {:error, "It's already in TV Shows."} =
             Import.move_to_library(item, library("TV Shows"))

    item = Repo.update!(Ecto.Changeset.change(item, status: "processing"))
    assert {:error, _} = Import.move_to_library(item, library("Movies"))
    assert File.exists?(Path.join(Libraries.inbox(library("TV Shows")), "Alien (1979)"))
  end

  test "a free path in a folder doesn't take a used name" do
    dir = Path.join(Cinema.Paths.media_dir(), "free")
    File.mkdir_p!(Path.join(dir, "Alien"))
    File.write!(Path.join(dir, "Alien.mkv"), "")

    assert Cinema.FS.free_path(dir, "Alien") == Path.join(dir, "Alien (2)")
    assert Cinema.FS.free_path(dir, "Alien.mkv") == Path.join(dir, "Alien (2).mkv")
    assert Cinema.FS.free_path(dir, "Heat") == Path.join(dir, "Heat")
  end
end
