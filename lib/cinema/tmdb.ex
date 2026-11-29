defmodule Cinema.TMDB do
  @moduledoc """
  The TMDB requests Cinema makes (all through `Cinema.Metadata`, so stored
  responses are used first), and pure functions that pick display fields out
  of the responses.

  "Everything" is fetched: details with every extra TMDB can append, all
  images in every language, every season and, in the background, every
  episode.
  """
  alias Cinema.{Metadata, Naming}

  @language "en-US"
  @movie_extras ~w(credits images videos external_ids keywords release_dates alternative_titles translations
                   recommendations similar watch/providers reviews lists)
  @tv_extras ~w(aggregate_credits credits content_ratings episode_groups external_ids images keywords videos
                alternative_titles translations recommendations similar screened_theatrically watch/providers
                reviews lists)
  @season_extras ~w(credits aggregate_credits images videos external_ids translations)
  @episode_extras ~w(credits images videos external_ids translations)

  defp get(path, params, opts), do: Metadata.get("tmdb", path, params, opts)

  def search_movie(query, year, opts \\ []),
    do:
      get(
        "/search/movie",
        %{query: query, year: year, language: @language, include_adult: false},
        opts
      )

  def search_tv(query, year, opts \\ []),
    do:
      get(
        "/search/tv",
        %{query: query, first_air_date_year: year, language: @language, include_adult: false},
        opts
      )

  def movie(id, opts \\ []), do: details("/movie/#{id}", opts)
  def tv(id, opts \\ []), do: details("/tv/#{id}", opts)
  def season(tv_id, n, opts \\ []), do: details("/tv/#{tv_id}/season/#{n}", opts)
  def episode(tv_id, s, e, opts \\ []), do: details("/tv/#{tv_id}/season/#{s}/episode/#{e}", opts)

  defp details(path, opts), do: get(path, details_params(path), opts)

  @doc "A stored details response, without ever calling the API."
  def stored_details(path), do: Metadata.stored("tmdb", path, details_params(path))

  defp details_params(path) do
    extras =
      cond do
        String.contains?(path, "/episode/") -> @episode_extras
        String.contains?(path, "/season/") -> @season_extras
        String.starts_with?(path, "/movie/") -> @movie_extras
        true -> @tv_extras
      end

    %{
      language: @language,
      append_to_response: Enum.join(extras, ","),
      include_image_language: "en,null"
    }
  end

  @doc "Every image of a title, in every language."
  def movie_images(id, opts \\ []), do: get("/movie/#{id}/images", %{}, opts)
  def tv_images(id, opts \\ []), do: get("/tv/#{id}/images", %{}, opts)

  def episode_group(id, opts \\ []),
    do: get("/tv/episode_group/#{id}", %{language: @language}, opts)

  # ---- Display fields (pure) ---------------------------------------------

  @doc "The fields of a movies row, from a movie's details."
  def movie_fields(d) do
    title = Naming.display_title(d["original_title"], d["title"])

    %{
      title: title,
      original_title: d["original_title"],
      sort_title: sort_key(title),
      year: year(d["release_date"]),
      release_date: date(d["release_date"]),
      overview: blank(d["overview"]),
      tagline: blank(d["tagline"]),
      runtime: positive(d["runtime"]),
      certification: movie_certification(d),
      vote_average: d["vote_average"],
      genres: Enum.map(d["genres"] || [], & &1["name"]),
      cast: cast(get_in(d, ["credits", "cast"])),
      crew: movie_crew(get_in(d, ["credits", "crew"])),
      poster_path: d["poster_path"],
      backdrop_path: d["backdrop_path"],
      logo_path: logo(d),
      imdb_id: d["imdb_id"] || get_in(d, ["external_ids", "imdb_id"])
    }
  end

  @doc "The fields of a shows row, from a show's details."
  def show_fields(d) do
    name = Naming.display_title(d["original_name"], d["name"])

    %{
      name: name,
      original_name: d["original_name"],
      sort_name: sort_key(name),
      year: year(d["first_air_date"]),
      first_air_date: date(d["first_air_date"]),
      last_air_date: date(d["last_air_date"]),
      status: d["status"],
      overview: blank(d["overview"]),
      tagline: blank(d["tagline"]),
      certification: tv_certification(d),
      vote_average: d["vote_average"],
      genres: Enum.map(d["genres"] || [], & &1["name"]),
      cast: cast(get_in(d, ["aggregate_credits", "cast"]) || get_in(d, ["credits", "cast"])),
      crew:
        Enum.map(
          d["created_by"] || [],
          &%{"name" => &1["name"], "job" => "Creator", "id" => &1["id"]}
        ),
      poster_path: d["poster_path"],
      backdrop_path: d["backdrop_path"],
      logo_path: logo(d),
      imdb_id: get_in(d, ["external_ids", "imdb_id"])
    }
  end

  def season_fields(s) do
    %{
      season_number: s["season_number"],
      name: s["name"],
      overview: blank(s["overview"]),
      air_date: date(s["air_date"]),
      poster_path: s["poster_path"],
      episode_count: length(s["episodes"] || [])
    }
  end

  def episode_fields(e) do
    %{
      season_number: e["season_number"],
      episode_number: e["episode_number"],
      name: e["name"],
      overview: blank(e["overview"]),
      air_date: date(e["air_date"]),
      runtime: positive(e["runtime"]),
      still_path: e["still_path"],
      vote_average: e["vote_average"]
    }
  end

  @doc "A title for sorting: lowercase, accents and a leading article dropped."
  def sort_key(title), do: Cinema.Match.normalize(title)

  defp cast(nil), do: []

  defp cast(people) do
    people
    |> Enum.take(20)
    |> Enum.map(fn p ->
      character = p["character"] || get_in(p, ["roles", Access.at(0), "character"])

      %{
        "id" => p["id"],
        "name" => p["name"],
        "character" => blank(character),
        "profile_path" => p["profile_path"]
      }
    end)
  end

  @crew_jobs ~w(Director Screenplay Writer Story Novel Characters Original\ Music\ Composer Director\ of\ Photography)

  defp movie_crew(nil), do: []

  defp movie_crew(crew) do
    crew
    |> Enum.filter(&(&1["job"] in @crew_jobs))
    |> Enum.uniq_by(&{&1["id"], &1["job"]})
    |> Enum.sort_by(&Enum.find_index(@crew_jobs, fn job -> job == &1["job"] end))
    |> Enum.map(&%{"id" => &1["id"], "name" => &1["name"], "job" => &1["job"]})
  end

  defp movie_certification(d) do
    (get_in(d, ["release_dates", "results"]) || [])
    |> Enum.find(&(&1["iso_3166_1"] == "US"))
    |> case do
      nil ->
        nil

      %{"release_dates" => dates} ->
        dates |> Enum.map(&blank(&1["certification"])) |> Enum.find(& &1)
    end
  end

  defp tv_certification(d) do
    (get_in(d, ["content_ratings", "results"]) || [])
    |> Enum.find_value(&(&1["iso_3166_1"] == "US" && blank(&1["rating"])))
  end

  defp logo(d) do
    (get_in(d, ["images", "logos"]) || [])
    |> Enum.sort_by(&{&1["iso_639_1"] != "en", -(&1["vote_average"] || 0)})
    |> Enum.find_value(& &1["file_path"])
  end

  defp year(<<y::binary-size(4), _::binary>>), do: String.to_integer(y)
  defp year(_), do: nil

  defp date(text) when is_binary(text) do
    case Date.from_iso8601(text) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp date(_), do: nil

  defp blank(text) when text in [nil, ""], do: nil
  defp blank(text), do: text

  defp positive(n) when is_integer(n) and n > 0, do: n
  defp positive(_), do: nil
end
