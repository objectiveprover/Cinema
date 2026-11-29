defmodule Cinema.FakeTMDB do
  @moduledoc """
  A small TMDB stand-in for tests, and for trying imports in development
  without a token (`CINEMA_FAKE_TMDB=1 iex -S mix phx.server`). It answers
  searches, details, seasons, episodes, episode groups and images for a
  fixed catalogue, as a Plug. Compiled in dev and test only.
  """
  import Plug.Conn

  @movies %{
    949 => %{"title" => "Heat", "original_title" => "Heat", "release_date" => "1995-12-15", "runtime" => 170, "genres" => ["Action", "Crime"]},
    11_111 => %{"title" => "Heat", "original_title" => "Heat", "release_date" => "1972-10-06", "runtime" => 100, "genres" => ["Drama"]},
    348 => %{"title" => "Alien", "original_title" => "Alien", "release_date" => "1979-05-25", "runtime" => 117, "genres" => ["Horror"]},
    603 => %{"title" => "The Matrix", "original_title" => "The Matrix", "release_date" => "1999-03-31", "runtime" => 136, "genres" => ["Action"]},
    194 => %{"title" => "Amélie", "original_title" => "Le Fabuleux Destin d'Amélie Poulain", "release_date" => "2001-04-25", "runtime" => 122, "genres" => ["Comedy"]}
  }

  # seasons: %{number => episode count}; episode_names: %{{season, episode} => name}
  @shows %{
    # TV movies among the specials, named after the show.
    90_100 => %{
      "name" => "Kojak",
      "original_name" => "Kojak",
      "first_air_date" => "1973-10-24",
      "seasons" => %{0 => 3, 1 => 2},
      "episode_names" => %{
        {0, 1} => "Kojak: The Belarus File",
        {0, 2} => "Kojak: The Price of Justice",
        {0, 3} => "Kojak: Ariana"
      }
    },
    70_523 => %{"name" => "Dark", "original_name" => "Dark", "first_air_date" => "2017-12-01", "seasons" => %{0 => 1, 1 => 3, 2 => 2}},
    61_222 => %{"name" => "Dark Matter", "original_name" => "Dark Matter", "first_air_date" => "2015-06-12", "seasons" => %{1 => 2}},
    1429 => %{
      "name" => "Attack on Titan",
      "original_name" => "進撃の巨人",
      "first_air_date" => "2013-04-07",
      "seasons" => %{1 => 3, 2 => 2}
    },
    30_983 => %{"name" => "Detective Conan", "original_name" => "名探偵コナン", "first_air_date" => "1996-01-08", "seasons" => %{1 => 2, 2 => 2}, "absolute_group" => "grp-conan"},
    # An anthology whose third season TMDB lists as a show of its own, and
    # enough "Terror" titles to push that one down a plain ranking.
    75_191 => %{"name" => "The Terror", "original_name" => "The Terror", "first_air_date" => "2018-03-25", "seasons" => %{1 => 2, 2 => 2}},
    245_703 => %{"name" => "The Terror: Devil in Silver", "original_name" => "The Terror: Devil in Silver", "first_air_date" => "2026-05-07", "seasons" => %{1 => 2}},
    90_001 => %{"name" => "Terror", "original_name" => "Terror", "first_air_date" => "2001-01-01", "seasons" => %{1 => 1}},
    90_002 => %{"name" => "Terror Tract", "original_name" => "Terror Tract", "first_air_date" => "2002-01-01", "seasons" => %{1 => 1}},
    90_003 => %{"name" => "Terror Train", "original_name" => "Terror Train", "first_air_date" => "2003-01-01", "seasons" => %{1 => 1}},
    90_004 => %{"name" => "Terror Lake", "original_name" => "Terror Lake", "first_air_date" => "2004-01-01", "seasons" => %{1 => 1}},
    90_005 => %{"name" => "Night Terror", "original_name" => "Night Terror", "first_air_date" => "2005-01-01", "seasons" => %{1 => 1}},
    90_006 => %{"name" => "Terror Bay", "original_name" => "Terror Bay", "first_air_date" => "2006-01-01", "seasons" => %{1 => 1}},
    90_007 => %{"name" => "Terror Isle", "original_name" => "Terror Isle", "first_air_date" => "2007-01-01", "seasons" => %{1 => 1}},
    90_008 => %{"name" => "Terror Hunt", "original_name" => "Terror Hunt", "first_air_date" => "2008-01-01", "seasons" => %{1 => 1}},
    90_009 => %{"name" => "Terror Zone", "original_name" => "Terror Zone", "first_air_date" => "2009-01-01", "seasons" => %{1 => 1}}
  }

  def movies, do: @movies
  @doc "The shows answered for, which a test may change for its own process (`:fake_tmdb_shows`)."
  def shows, do: Process.get(:fake_tmdb_shows, @shows)

  @doc "Use as a `Req.Test` stub: `Req.Test.stub(Cinema.Metadata.TMDB, &Cinema.FakeTMDB.call/1)`."
  def call(conn) do
    conn = fetch_query_params(conn)
    # A test that wants to count requests opts in for its own process.
    if Process.get(:fake_tmdb_notify),
      do: send(self(), {:tmdb_request, conn.request_path, conn.query_params})

    route(conn, String.split(conn.request_path, "/", trim: true))
  end

  defp route(conn, ["3", "search", "movie"]) do
    query = Cinema.Match.normalize(conn.query_params["query"])
    year = conn.query_params["year"]

    results =
      for {id, m} <- @movies,
          String.contains?(Cinema.Match.normalize(m["title"]), query) or
            String.contains?(Cinema.Match.normalize(m["original_title"]), query),
          year in [nil, ""] or String.starts_with?(m["release_date"], year),
          do: movie_summary(id, m)

    json(conn, %{"page" => 1, "results" => results, "total_results" => length(results)})
  end

  defp route(conn, ["3", "search", "tv"]) do
    query = Cinema.Match.normalize(conn.query_params["query"])
    year = conn.query_params["first_air_date_year"]

    results =
      for {id, s} <- shows(),
          String.contains?(Cinema.Match.normalize(s["name"]), query),
          year in [nil, ""] or String.starts_with?(s["first_air_date"], year),
          do: show_summary(id, s)

    json(conn, %{"page" => 1, "results" => results})
  end

  defp route(conn, ["3", "movie", id]) do
    with_title(conn, @movies, id, fn id, m ->
      movie_summary(id, m)
      |> Map.merge(%{
        "runtime" => m["runtime"],
        "genres" => Enum.with_index(m["genres"], &%{"id" => &2, "name" => &1}),
        "tagline" => "Tagline #{id}",
        "credits" => %{
          "cast" => [%{"id" => 1, "name" => "Actor #{id}", "character" => "Lead", "profile_path" => "/p#{id}.jpg"}],
          "crew" => [%{"id" => 2, "name" => "Director #{id}", "job" => "Director"}]
        },
        "release_dates" => %{"results" => [%{"iso_3166_1" => "US", "release_dates" => [%{"certification" => "R"}]}]},
        "images" => %{"logos" => [%{"file_path" => "/logo#{id}.png", "iso_639_1" => "en"}]},
        "external_ids" => %{"imdb_id" => "tt#{id}"}
      })
    end)
  end

  defp route(conn, ["3", "movie", id, "images"]) do
    with_title(conn, @movies, id, fn id, _ ->
      %{"id" => id, "posters" => [%{"file_path" => "/m#{id}.jpg"}, %{"file_path" => "/m#{id}-de.jpg"}], "backdrops" => [%{"file_path" => "/b#{id}.jpg"}], "logos" => []}
    end)
  end

  defp route(conn, ["3", "tv", "episode_group", group]) do
    case Enum.find(shows(), fn {_, s} -> s["absolute_group"] == group end) do
      nil ->
        not_found(conn)

      {_id, s} ->
        episodes = for {season, count} <- Enum.sort(s["seasons"]), season > 0, e <- 1..count, do: {season, e}

        # The absolute order puts season 2 first, to tell it from counting seasons.
        ordered = Enum.sort_by(episodes, fn {season, e} -> {-season, e} end)

        json(conn, %{
          "id" => group,
          "type" => 2,
          "groups" => [
            %{"order" => 0, "episodes" => Enum.with_index(ordered, fn {season, e}, i -> %{"order" => i, "season_number" => season, "episode_number" => e} end)}
          ]
        })
    end
  end

  defp route(conn, ["3", "tv", id]) do
    with_title(conn, shows(), id, fn id, s ->
      show_summary(id, s)
      |> Map.merge(%{
        "seasons" => for({n, count} <- Enum.sort(s["seasons"]), do: %{"season_number" => n, "episode_count" => count}),
        "genres" => [%{"id" => 1, "name" => "Drama"}],
        "created_by" => [%{"id" => 3, "name" => "Creator #{id}"}],
        "aggregate_credits" => %{"cast" => [%{"id" => 4, "name" => "Actor #{id}", "roles" => [%{"character" => "Someone"}]}]},
        "episode_groups" => %{"results" => List.wrap(s["absolute_group"] && %{"id" => s["absolute_group"], "type" => 2})},
        "external_ids" => %{"imdb_id" => "tt#{id}"}
      })
    end)
  end

  defp route(conn, ["3", "tv", id, "images"]) do
    with_title(conn, shows(), id, fn id, _ -> %{"id" => id, "posters" => [%{"file_path" => "/t#{id}.jpg"}], "backdrops" => [], "logos" => []} end)
  end

  defp route(conn, ["3", "tv", id, "season", n]) do
    with_title(conn, shows(), id, fn id, s ->
      n = String.to_integer(n)

      case s["seasons"][n] do
        nil -> nil
        count -> %{"season_number" => n, "name" => "Season #{n}", "episodes" => Enum.map(1..count//1, &episode(id, s, n, &1))}
      end
    end)
  end

  defp route(conn, ["3", "tv", id, "season", n, "episode", e]) do
    with_title(conn, shows(), id, fn id, s ->
      {n, e} = {String.to_integer(n), String.to_integer(e)}
      if (s["seasons"][n] || 0) >= e, do: episode(id, s, n, e)
    end)
  end

  # Flat colour fields stand in for artwork, the same colour for the same file.
  @images Enum.map(
            ~w(/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAgICAkICQsLCwsLCw0MDQ0NDQ0NDQ0NDQ0ODg4REREODg4NDQ4OEBARERITEhERERETExQUFBgYFxccHB0iIin/xABNAAEBAAAAAAAAAAAAAAAAAAAABwEBAQEAAAAAAAAAAAAAAAAAAAMEEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAPAAoAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AmADSiAAAAAAAAAAAAAAAAAAAAAA//9k= /9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAgICAkICQsLCwsLCw0MDQ0NDQ0NDQ0NDQ0ODg4REREODg4NDQ4OEBARERITEhERERETExQUFBgYFxccHB0iIin/xABMAAEBAAAAAAAAAAAAAAAAAAAABgEBAQAAAAAAAAAAAAAAAAAAAAUQAQAAAAAAAAAAAAAAAAAAAAARAQAAAAAAAAAAAAAAAAAAAAD/wAARCAA8ACgDASIAAhEAAxEA/9oADAMBAAIRAxEAPwCVAV00AAAAAAAAAAAAAAAAAAAAAB//2Q== /9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAgICAkICQsLCwsLCw0MDQ0NDQ0NDQ0NDQ0ODg4REREODg4NDQ4OEBARERITEhERERETExQUFBgYFxccHB0iIin/xABMAAEBAAAAAAAAAAAAAAAAAAAAAgEBAQAAAAAAAAAAAAAAAAAAAAUQAQAAAAAAAAAAAAAAAAAAAAARAQAAAAAAAAAAAAAAAAAAAAD/wAARCAA8ACgDASIAAhEAAxEA/9oADAMBAAIRAxEAPwCgEFNAAAAAAAAAAAAAAAAAAAAAAf/Z /9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAgICAkICQsLCwsLCw0MDQ0NDQ0NDQ0NDQ0ODg4REREODg4NDQ4OEBARERITEhERERETExQUFBgYFxccHB0iIin/xABMAAEBAAAAAAAAAAAAAAAAAAAABgEBAQAAAAAAAAAAAAAAAAAAAAUQAQAAAAAAAAAAAAAAAAAAAAARAQAAAAAAAAAAAAAAAAAAAAD/wAARCAA8ACgDASIAAhEAAxEA/9oADAMBAAIRAxEAPwC4AU0gAAAAAAAAAAAAAAAAAAAAAB//2Q== /9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAgICAkICQsLCwsLCw0MDQ0NDQ0NDQ0NDQ0ODg4REREODg4NDQ4OEBARERITEhERERETExQUFBgYFxccHB0iIin/xABNAAEBAAAAAAAAAAAAAAAAAAAABQEBAQEAAAAAAAAAAAAAAAAAAAUGEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAPAAoAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AkgJjdAAAAAAAAAAAAAAAAAAAAAAP/9k= /9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAgICAkICQsLCwsLCw0MDQ0NDQ0NDQ0NDQ0ODg4REREODg4NDQ4OEBARERITEhERERETExQUFBgYFxccHB0iIin/xABNAAEBAAAAAAAAAAAAAAAAAAAABAEBAQEAAAAAAAAAAAAAAAAAAAYHEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAPAAoAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AvATLQwAAAAAAAAAAAAAAAAAAAAAH/9k=),
            &Base.decode64!/1
          )

  defp route(conn, ["t", "p", size, file]) when size in ["original", "w185", "w300", "w342", "w500", "w780", "w1280"] do
    image = Enum.at(@images, :erlang.phash2(file, length(@images)))
    conn |> put_resp_content_type("image/jpeg") |> send_resp(200, image)
  end

  defp route(conn, _), do: not_found(conn)

  defp episode(id, show, season, e) do
    %{
      "season_number" => season,
      "episode_number" => e,
      "name" => (show["episode_names"] || %{})[{season, e}] || if(e == 2, do: "Episode #{e}", else: "Title #{season}x#{e}"),
      "overview" => "Overview #{season}x#{e}",
      "runtime" => 50,
      "air_date" => "2017-12-0#{e}",
      "still_path" => "/s#{id}-#{season}-#{e}.jpg"
    }
  end

  defp movie_summary(id, m) do
    m
    |> Map.take(~w(title original_title release_date))
    |> Map.merge(%{"id" => id, "overview" => "About #{m["title"]}", "poster_path" => "/m#{id}.jpg", "backdrop_path" => "/b#{id}.jpg", "popularity" => 10.0})
  end

  defp show_summary(id, s) do
    s
    |> Map.take(~w(name original_name first_air_date))
    |> Map.merge(%{"id" => id, "overview" => "About #{s["name"]}", "poster_path" => "/t#{id}.jpg", "backdrop_path" => "/tb#{id}.jpg", "popularity" => 5.0})
  end

  defp with_title(conn, catalogue, id, build) do
    with {n, ""} <- Integer.parse(id),
         %{} = data <- catalogue[n],
         %{} = body <- build.(n, data) do
      json(conn, body)
    else
      _ -> not_found(conn)
    end
  end

  defp json(conn, body), do: conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(body))

  defp not_found(conn),
    do: conn |> put_resp_content_type("application/json") |> send_resp(404, ~s({"success":false,"status_code":34}))
end
