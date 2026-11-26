defmodule Cinema.Import.Kind do
  @moduledoc """
  What differs between kinds of library: how a video is matched to a title,
  how the title is catalogued, and where its files go. `Cinema.Import.Run`
  does everything else the same way for every kind, so a new kind (anime,
  say) is one more module implementing these callbacks.
  """

  alias Cinema.Libraries.Library

  @typedoc "A video from `Cinema.Import.Release.classify/1`."
  @type video :: map

  @doc """
  Identifies the title (and, for shows, the episode) a video is, from the
  user's choice (`manual`), a `{tmdb-N}` tag, or a search.
  """
  @callback match(video, manual :: map) ::
              {:ok, match :: map}
              | {:unmatched, %{reason: String.t(), candidates: list}}
              | {:error, String.t()}

  @doc """
  Fetches the title's data (stored first; `force: true` asks the API again)
  and writes it into the catalogue.
  """
  @callback catalogue(Library.t(), tmdb_id :: integer, opts :: keyword) ::
              {:ok, title :: struct} | {:error, String.t()}

  @doc """
  Settles what exactly the video is, once the title is catalogued.
  `{:not_listed, season, reason}` says the catalogue lacks the episode, so
  asking the API again (`refresh_seasons/2`) may find it.
  """
  @callback resolve(video, match :: map, title :: struct) ::
              {:ok, assignment :: map}
              | {:unmatched, String.t()}
              | {:not_listed, season :: integer, String.t()}

  @doc """
  Asks the API again for the title and these seasons, replacing what's
  stored and catalogued; returns the updated title.
  """
  @callback refresh_seasons(title :: struct, seasons :: [integer]) ::
              {:ok, title :: struct} | {:error, String.t()}

  @optional_callbacks refresh_seasons: 2

  @doc "Files already in the library for the same thing (duplicates)."
  @callback existing(assignment :: map) :: [Cinema.Catalog.MediaFile.t()]

  @doc "Where the video goes, relative to the library's directory."
  @callback destination(assignment :: map, ext :: String.t(), opts :: keyword) :: Path.t()

  @doc "The folder extras of the title (and season) go in, relative to the library."
  @callback extras_dir(title :: struct, season :: integer | nil) :: Path.t()

  @doc "The fields of the video's `media_files` row and the episodes it holds."
  @callback file_fields(assignment :: map) :: {map, [Cinema.Catalog.Episode.t()]}

  @doc "How the user is shown a matched video."
  @callback describe(assignment :: map) :: String.t()

  def for(%Library{kind: "movies"}), do: Cinema.Import.Movies
  def for(%Library{kind: "shows"}), do: Cinema.Import.Shows
end
