defmodule Cinema.HousekeepingTest do
  use Cinema.DataCase

  import Cinema.LibraryFixtures
  alias Cinema.{Catalog, Libraries, Paths, Trash}
  alias Cinema.Catalog.{Manage, MediaFile, Movie}

  setup_all do
    ensure_clips()
  end

  setup :fresh_media

  describe "trash" do
    test "a removed title can be moved back and is imported again" do
      imported!("Movies", "Alien.1979.mkv")
      alien = Repo.get_by!(Movie, tmdb_id: 348)
      Manage.remove_title(alien)

      assert [%{library: "Movies", files: ["Alien (1979) {tmdb-348}/Alien (1979).mkv"]} = entry] =
               Trash.list()

      assert :ok = Trash.restore(entry.name)
      assert Trash.list() == []

      inbox = Libraries.inbox(library("Movies"))
      assert File.exists?(Path.join([inbox, "Alien (1979) {tmdb-348}", "Alien (1979).mkv"]))
      assert %{status: "done"} = import!("Movies", "Alien (1979) {tmdb-348}")
      assert library_files("Movies") == ["Alien (1979) {tmdb-348}/Alien (1979).mkv"]
    end

    test "entries older than the setting are deleted, newer ones kept" do
      old = Path.join(Paths.trash_dir(), "2026-01-01 120000 Movies")
      new = Path.join(Paths.trash_dir(), "2026-11-20 120000 Movies")
      for dir <- [old, new], do: File.mkdir_p!(dir) && File.write!(Path.join(dir, "a.nfo"), "x")

      assert Trash.expire(30, ~U[2026-11-26 12:00:00Z]) == 1
      assert [%{name: "2026-11-20 120000 Movies"}] = Trash.list()

      Trash.delete("2026-11-20 120000 Movies")
      assert Trash.list() == []
    end

    test "names that aren't entries are refused" do
      assert {:error, _} = Trash.delete("..")
      assert {:error, _} = Trash.restore("../Movies")
      assert File.dir?(Paths.trash_dir())
    end
  end

  test "reconcile hides titles whose files are gone, and brings them back" do
    imported!("Movies", "Alien.1979.mkv")
    movies = library("Movies")
    path = Path.join(Libraries.dir(movies), "Alien (1979) {tmdb-348}/Alien (1979).mkv")
    File.rename!(path, path <> ".away")

    assert Cinema.Catalog.Reconcile.run() == 1
    assert [%{missing: true}] = Repo.all(MediaFile)
    assert Catalog.browse(movies) == []

    File.rename!(path <> ".away", path)
    assert Cinema.Catalog.Reconcile.run() == 1
    assert [%{title: "Alien"}] = Catalog.browse(movies)
    assert Cinema.Catalog.Reconcile.run() == 0
  end
end
