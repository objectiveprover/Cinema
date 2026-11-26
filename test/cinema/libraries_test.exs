defmodule Cinema.LibrariesTest do
  use Cinema.DataCase

  alias Cinema.{Libraries, Paths}

  setup do
    File.rm_rf!(Paths.media_dir())
    Libraries.ensure_defaults()
    :ok
  end

  test "Movies and TV Shows exist from the start, with their folders and inboxes" do
    assert [
             %{name: "Movies", kind: "movies", slug: "movies"},
             %{name: "TV Shows", kind: "shows", slug: "tv-shows"}
           ] =
             Libraries.list()

    for name <- ["Movies", "TV Shows", "Inbox/Movies", "Inbox/TV Shows", "Inbox/.trash"],
        do: assert(File.dir?(Path.join(Paths.media_dir(), name)), name)
  end

  test "ensure_defaults doesn't bring back a removed library" do
    [movies | _] = Libraries.list()
    :ok = Libraries.remove(movies)
    Libraries.ensure_defaults()
    assert ["TV Shows"] = Enum.map(Libraries.list(), & &1.name)
    assert File.dir?(Path.join(Paths.media_dir(), "Movies")), "files stay on disk"
  end

  test "a new library gets its folders and goes last" do
    assert {:ok, anime} = Libraries.create(%{name: "Anime", kind: "shows"})
    assert File.dir?(Libraries.dir(anime)) and File.dir?(Libraries.inbox(anime))
    assert List.last(Libraries.list()).id == anime.id
  end

  test "names must be usable as folder names, unique, and not reserved" do
    assert {:error, changeset} = Libraries.create(%{name: "a/b", kind: "movies"})
    assert changeset.errors[:name]
    assert {:error, changeset} = Libraries.create(%{name: "Movies", kind: "movies"})
    assert changeset.errors[:name]
    assert {:error, changeset} = Libraries.create(%{name: "Inbox", kind: "movies"})
    assert changeset.errors[:dir_name]
    assert {:error, changeset} = Libraries.create(%{name: "Cartoons", kind: "music"})
    assert changeset.errors[:kind]
  end

  test "renaming moves both folders and keeps their contents" do
    [movies | _] = Libraries.list()
    File.write!(Path.join(Libraries.dir(movies), "keep.txt"), "x")

    assert {:ok, films} = Libraries.rename(movies, "Films")
    assert films.slug == "films"
    assert File.exists?(Path.join([Paths.media_dir(), "Films", "keep.txt"]))
    assert File.dir?(Path.join([Paths.media_dir(), "Inbox", "Films"]))
    refute File.exists?(Path.join(Paths.media_dir(), "Movies"))
  end

  test "renaming onto an existing folder is refused" do
    [movies | _] = Libraries.list()
    File.mkdir_p!(Path.join(Paths.media_dir(), "Films"))
    assert {:error, message} = Libraries.rename(movies, "Films")
    assert message =~ "already exists"
    assert File.dir?(Libraries.dir(movies))
  end

  test "moving changes the Home order" do
    [movies, tv] = Libraries.list()
    Libraries.move(tv, :up)
    assert Enum.map(Libraries.list(), & &1.id) == [tv.id, movies.id]
    Libraries.move(tv, :up)
    assert Enum.map(Libraries.list(), & &1.id) == [tv.id, movies.id]
  end
end
