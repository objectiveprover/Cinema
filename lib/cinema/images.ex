defmodule Cinema.Images do
  @moduledoc """
  Downloads a title's images into `metadata/images/`, read from its stored
  responses (never a new request for data).

  * `primary`: what the pages show, at the sizes they show it: poster,
    backdrop, logo, season posters, episode stills and cast photos.
  * `all`: every image listed for the title in any response (every poster,
    backdrop and logo in every language, every still, every profile photo),
    at original size.
  """
  use Oban.Worker,
    queue: :images,
    max_attempts: 5,
    unique: [keys: [:type, :tmdb_id, :scope], period: 3600]

  alias Cinema.Metadata

  @sizes %{
    poster: ~w(w342 w780),
    backdrop: ~w(w780 w1280),
    logo: ~w(w500),
    still: ~w(w300 w780),
    profile: ~w(w185)
  }

  @doc "The sizes the pages use for each kind of image."
  def sizes, do: @sizes

  @doc "Every size images are served at."
  def all_sizes, do: ["original" | @sizes |> Map.values() |> List.flatten() |> Enum.uniq()]

  @impl true
  def perform(%Oban.Job{args: %{"type" => type, "tmdb_id" => id, "scope" => scope}}) do
    failures =
      type
      |> responses(id)
      |> wanted(scope)
      |> Enum.reject(fn {path, size} -> File.exists?(Metadata.image_path(path, size)) end)
      |> Enum.reject(fn {path, size} -> match?({:ok, _}, Metadata.image(path, size)) end)

    if failures == [],
      do: :ok,
      else: {:error, "#{length(failures)} images couldn't be downloaded"}
  end

  # Stored responses only: images never cause a data request.
  defp responses("movie", id) do
    stored(["/movie/#{id}"], "/movie/#{id}/images")
  end

  defp responses("show", id) do
    {:ok, tv} = stored_one("/tv/#{id}")
    seasons = for %{"season_number" => n} <- tv["seasons"] || [], do: "/tv/#{id}/season/#{n}"

    episodes =
      for path <- seasons,
          {:ok, season} <- [stored_one(path)],
          %{"season_number" => s, "episode_number" => e} <- season["episodes"] || [],
          do: "/tv/#{id}/season/#{s}/episode/#{e}"

    stored(["/tv/#{id}" | seasons ++ episodes], "/tv/#{id}/images")
  end

  defp stored(detail_paths, images_path) do
    details = for path <- detail_paths, {:ok, body} <- [stored_one(path)], do: body
    images = for {:ok, body} <- [Metadata.stored("tmdb", images_path)], do: body
    details ++ images
  end

  defp stored_one(path), do: Cinema.TMDB.stored_details(path)

  @doc "`{file_path, size}` pairs to download from these responses (pure)."
  def wanted(responses, "primary") do
    for body <- responses,
        {kind, path} <- primary(body),
        size <- Map.fetch!(@sizes, kind),
        uniq: true,
        do: {path, size}
  end

  def wanted(responses, "all") do
    for body <- responses, path <- all_paths(body), uniq: true, do: {path, "original"}
  end

  defp primary(body) do
    logo = get_in(body, ["images", "logos"]) |> List.wrap() |> Enum.find_value(& &1["file_path"])

    ([
       {:poster, body["poster_path"]},
       {:backdrop, body["backdrop_path"]},
       {:logo, logo},
       {:still, body["still_path"]}
     ] ++
       for(e <- body["episodes"] || [], do: {:still, e["still_path"]}) ++
       for(
         p <-
           Enum.take(
             get_in(body, ["credits", "cast"]) || get_in(body, ["aggregate_credits", "cast"]) ||
               [],
             20
           ),
         do: {:profile, p["profile_path"]}
       ))
    |> Enum.filter(fn {_, path} -> is_binary(path) end)
  end

  # Every "…_path" value anywhere in a response that names an image file.
  defp all_paths(map) when is_map(map) do
    Enum.flat_map(map, fn
      {key, "/" <> _ = path}
      when key in ~w(file_path poster_path backdrop_path still_path profile_path logo_path) ->
        [path]

      {_, value} ->
        all_paths(value)
    end)
  end

  defp all_paths(list) when is_list(list), do: Enum.flat_map(list, &all_paths/1)
  defp all_paths(_), do: []
end
