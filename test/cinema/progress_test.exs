defmodule Cinema.ProgressTest do
  use Cinema.DataCase

  import Cinema.LibraryFixtures
  alias Cinema.{Catalog, Progress}
  alias Cinema.Catalog.{Movie, Show}

  setup_all do
    ensure_clips()
  end

  setup :fresh_media

  test "finished means at the end or into the last 5%" do
    refute Progress.finished?(100.0, nil)
    refute Progress.finished?(940.0, 1000.0)
    assert Progress.finished?(950.0, 1000.0)
  end

  describe "record" do
    setup do
      imported!("Movies", "Alien.1979.mkv")
      %{movie: Repo.get_by!(Movie, tmdb_id: 348)}
    end

    test "nothing is kept before the first minute", %{movie: movie} do
      Progress.record("movie", movie.id, 30.0, 6000.0)
      assert Progress.get("movie", movie.id) == nil
    end

    test "a position is kept, then finished near the end", %{movie: movie} do
      Progress.record("movie", movie.id, 600.0, 6000.0)
      assert %{position: 600.0, finished: false} = progress = Progress.get("movie", movie.id)
      assert Progress.in_progress?(progress)

      Progress.record("movie", movie.id, 5800.0, 6000.0)
      assert %{finished: true} = Progress.get("movie", movie.id)
    end

    test "watched by hand, and back", %{movie: movie} do
      Progress.set_watched("movie", [movie.id], true)
      assert %{finished: true} = Progress.get("movie", movie.id)
      Progress.set_watched("movie", [movie.id], false)
      assert Progress.get("movie", movie.id) == nil
    end
  end

  describe "shows" do
    setup do
      drop("TV Shows", [
        {"Dark/Dark.S01E01.mkv", :video},
        {"Dark/Dark.S01E02.mkv", :video},
        {"Dark/Dark.S01E03.mkv", :video},
        {"Dark/Dark.S00E01.mkv", :video}
      ])

      %{status: "done"} = import!("TV Shows", "Dark")
      show = Repo.get_by!(Show, tmdb_id: 70_523)
      ep = fn s, e -> Catalog.episode(show.id, s, e) end
      %{show: show, ep: ep}
    end

    test "a show never watched opens on its first regular episode", %{show: show} do
      assert %{season_number: 1, episode_number: 1} = Progress.next_episode(show)
      assert Progress.continue_watching() == []
    end

    test "an episode in progress is where the show opens and continues", %{show: show, ep: ep} do
      Progress.record("episode", ep.(1, 2).id, 300.0, 3000.0)
      assert %{episode_number: 2} = Progress.next_episode(show)

      assert [%{episode: %{episode_number: 2}, progress: %{position: 300.0}}] =
               Progress.continue_watching()
    end

    test "after a finished episode comes the next one", %{show: show, ep: ep} do
      Progress.set_watched("episode", [ep.(1, 1).id], true)
      assert %{episode_number: 2} = Progress.next_episode(show)
      assert [%{episode: %{episode_number: 2}, progress: nil}] = Progress.continue_watching()
    end

    test "a show with everything watched leaves Continue watching", %{ep: ep} do
      ids = for {s, e} <- [{1, 1}, {1, 2}, {1, 3}, {0, 1}], do: ep.(s, e).id
      Progress.set_watched("episode", ids, true)
      assert Progress.continue_watching() == []
    end
  end

  describe "recommended movies" do
    setup do
      for name <- ["Alien.1979.mkv", "Heat.1995.mkv", "The.Matrix.1999.mkv"],
          do: imported!("Movies", name)

      %{movies: Map.new(Repo.all(Movie), &{&1.title, &1})}
    end

    test "the movie being watched comes first, finished ones not at all", %{movies: movies} do
      Progress.record("movie", movies["Heat"].id, 900.0, 6000.0)
      Progress.set_watched("movie", [movies["Alien"].id], true)

      assert [%{movie: %{title: "Heat"}, progress: %{}}, %{movie: %{title: "The Matrix"}}] =
               Progress.recommended_movies()
    end

    test "the order holds for a day" do
      assert Progress.recommended_movies() == Progress.recommended_movies()
    end
  end

  test "mix alternates liked genres with the newest (pure)" do
    m = fn id, genres -> %Movie{id: id, genres: genres} end
    movies = [m.(1, ["Drama"]), m.(2, ["Horror"]), m.(3, ["Drama"]), m.(4, ["Comedy"])]
    picks = Progress.mix(movies, %{"Drama" => 2}, ~D[2026-11-26], 4)

    assert Enum.sort(Enum.map(picks, & &1.id)) == [1, 2, 3, 4]
    assert hd(picks).genres == ["Drama"]
  end
end
