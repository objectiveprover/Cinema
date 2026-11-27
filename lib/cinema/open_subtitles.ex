defmodule Cinema.OpenSubtitles do
  @moduledoc """
  Finding subtitles for a video on OpenSubtitles.com, on demand.

  Searches go through `Cinema.Metadata` (a search made before is answered
  from the store). Results are ranked by:

  1. the file's OpenSubtitles hash matching exactly (made for this release);
  2. how close the subtitle's release name is to the video's original file
     name (the one it was imported with);
  3. how often it has been downloaded.

  A chosen subtitle is downloaded once (kept in `metadata/opensubtitles/`)
  and saved next to the video like any other subtitle file.
  """
  import Bitwise

  alias Cinema.{Libraries, Match, Metadata, Naming, Paths, Repo, Settings}
  alias Cinema.Catalog.{MediaFile, SubtitleFile}
  alias Cinema.Metadata.OpenSubtitles, as: API

  def configured?,
    do:
      Cinema.Env.get(:opensubtitles_api_key) != nil or
        Application.get_env(:cinema, API, [])[:api_key] != nil

  @doc """
  Search results for a video, best first. A search made before is answered
  from the store unless `force: true` (new uploads appear over time).
  """
  def search(%MediaFile{} = file, languages \\ Settings.get(:subtitle_languages), opts \\ []) do
    file = Repo.preload(file, [:library, :movie, :show, :episodes])
    path = Path.join(Libraries.dir(file.library), file.path)

    params =
      %{languages: languages |> Enum.sort() |> Enum.join(","), moviehash: moviehash(path)}
      |> Map.merge(target(file))

    case Metadata.get("opensubtitles", "/subtitles", params, opts) do
      {:ok, %{"data" => data}} ->
        {:ok, data |> Enum.map(&result/1) |> rank(file.original_name)}

      {:ok, _} ->
        {:ok, []}

      {:error, :no_key} ->
        {:error, "Add OPENSUBTITLES_API_KEY to the env file to search OpenSubtitles."}

      {:error, {:http, status}} ->
        {:error, "OpenSubtitles answered with an error (HTTP #{status})."}

      {:error, reason} ->
        {:error, "Couldn't reach OpenSubtitles: #{inspect(reason)}"}
    end
  end

  defp target(%{role: "movie", movie: %{tmdb_id: id}}), do: %{tmdb_id: id, type: "movie"}

  # A season taken from another TMDB entry is searched for there.
  defp target(%{role: "episode", show: %Cinema.Catalog.Show{} = show, episodes: [e | _]}) do
    {id, season} = Cinema.Catalog.SeasonSource.target(show, e.season_number)

    %{
      parent_tmdb_id: id,
      season_number: season,
      episode_number: e.episode_number,
      type: "episode"
    }
  end

  defp target(_), do: %{}

  defp result(%{"attributes" => a}) do
    file = List.first(a["files"] || []) || %{}

    %{
      file_id: file["file_id"],
      file_name: file["file_name"],
      language: a["language"],
      release: a["release"] || file["file_name"] || "",
      hash_match: a["moviehash_match"] == true,
      sdh: a["hearing_impaired"] == true,
      forced: a["foreign_parts_only"] == true,
      downloads: a["download_count"] || 0
    }
  end

  @doc "Results ranked for a video originally named `original_name` (pure)."
  def rank(results, original_name) do
    name = Path.rootname(original_name || "")

    results
    |> Enum.filter(& &1.file_id)
    |> Enum.sort_by(
      &{not &1.hash_match, -Float.round(Match.similarity(&1.release, name), 2), -&1.downloads}
    )
  end

  @doc """
  The OpenSubtitles hash of a file: its size plus the 64-bit little-endian
  words of its first and last 64 KiB, modulo 2^64, as 16 hex digits.
  """
  def moviehash(path) do
    size = File.stat!(path).size
    chunk = min(65_536, size)
    {:ok, io} = :file.open(path, [:read, :binary, :raw])

    try do
      {:ok, head} = :file.pread(io, 0, chunk)
      {:ok, tail} = :file.pread(io, size - chunk, chunk)
      sum = Enum.reduce(words(head) ++ words(tail), size, &(&1 + &2)) &&& 0xFFFFFFFFFFFFFFFF
      sum |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(16, "0")
    after
      :file.close(io)
    end
  end

  defp words(bin), do: for(<<w::little-64 <- bin>>, do: w)

  @doc "Downloads a result and saves it next to the video."
  def download(%MediaFile{} = file, result) do
    file = Repo.preload(file, [:library, :subtitles])

    with {:ok, content} <- content(result.file_id) do
      dir = Libraries.dir(file.library)
      base = Path.rootname(file.path)
      language = Cinema.Languages.code(result.language) || result.language

      dest =
        Stream.iterate(1, &(&1 + 1))
        |> Stream.map(
          &Naming.subtitle_file(base, ".srt",
            language: language,
            sdh: result.sdh,
            forced: result.forced,
            n: if(&1 > 1, do: &1)
          )
        )
        |> Enum.find(&(not File.exists?(Path.join(dir, &1))))

      File.write!(Path.join(dir, dest), content)

      {:ok,
       Repo.insert!(%SubtitleFile{
         file_id: file.id,
         path: dest,
         language: language,
         forced: result.forced,
         sdh: result.sdh,
         source: "opensubtitles",
         original_name: result.file_name
       })}
    end
  end

  # A subtitle downloaded once is kept, so it never costs another download.
  defp content(file_id) do
    cached = Path.join([Paths.metadata_dir(), "opensubtitles", "#{file_id}.srt"])

    if File.exists?(cached) do
      File.read(cached)
    else
      with {:ok, token} <- token(),
           {:ok, link} <- link(file_id, token),
           {:ok, body} <- API.fetch(link) do
        File.mkdir_p!(Path.dirname(cached))
        File.write!(cached, body)
        {:ok, body}
      end
    end
  end

  defp link(file_id, token) do
    case API.post("/download", %{file_id: file_id}, token) do
      {:ok, 200, body} ->
        Metadata.record("opensubtitles", "/download", %{file_id: file_id}, 200, body)
        {:ok, JSON.decode!(body)["link"]}

      {:ok, 406, _} ->
        {:error, "Today's OpenSubtitles downloads are used up."}

      {:ok, 401, _} ->
        :persistent_term.erase({__MODULE__, :token})

        {:error,
         "OpenSubtitles refused the account; check OPENSUBTITLES_USERNAME and OPENSUBTITLES_PASSWORD."}

      {:ok, status, _} ->
        {:error, "OpenSubtitles answered with an error (HTTP #{status})."}

      {:error, reason} ->
        {:error, "Couldn't reach OpenSubtitles: #{inspect(reason)}"}
    end
  end

  # Logging in gives a token that lasts a day.
  defp token do
    case :persistent_term.get({__MODULE__, :token}, nil) do
      {token, until} when until > 0 ->
        if System.system_time(:second) < until, do: {:ok, token}, else: login()

      _ ->
        login()
    end
  end

  defp login do
    with {:ok, user, pass} <- API.credentials(),
         {:ok, 200, body} <- API.post("/login", %{username: user, password: pass}) do
      token = JSON.decode!(body)["token"]
      :persistent_term.put({__MODULE__, :token}, {token, System.system_time(:second) + 20 * 3600})
      {:ok, token}
    else
      {:error, :no_account} ->
        {:error,
         "Add OPENSUBTITLES_USERNAME and OPENSUBTITLES_PASSWORD to the env file to download."}

      {:error, :no_key} ->
        {:error, "Add OPENSUBTITLES_API_KEY to the env file."}

      {:ok, _, _} ->
        {:error,
         "OpenSubtitles refused the account; check OPENSUBTITLES_USERNAME and OPENSUBTITLES_PASSWORD."}

      {:error, reason} ->
        {:error, "Couldn't reach OpenSubtitles: #{inspect(reason)}"}
    end
  end
end
