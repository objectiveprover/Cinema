defmodule Cinema.Import.EpisodeDetails do
  @moduledoc """
  Fetches every episode of a show with all its extras (credits, images,
  videos…), after the show is imported; stored responses are skipped. Then
  queues the download of all the show's images.
  """
  use Oban.Worker,
    queue: :metadata,
    priority: 3,
    max_attempts: 5,
    unique: [keys: [:tmdb_id], period: 3600]

  alias Cinema.TMDB

  @impl true
  def perform(%Oban.Job{args: %{"tmdb_id" => tmdb_id}}) do
    with {:ok, details} <- TMDB.tv(tmdb_id) do
      failures =
        for %{"season_number" => s} <- details["seasons"] || [],
            {:ok, season} <- [TMDB.season(tmdb_id, s)],
            %{"episode_number" => e} <- season["episodes"] || [],
            result = TMDB.episode(tmdb_id, s, e),
            not match?({:ok, _}, result) and result != {:error, :not_found},
            do: {s, e}

      Oban.insert(
        Cinema.Images.new(%{"type" => "show", "tmdb_id" => tmdb_id, "scope" => "all"},
          priority: 3
        )
      )

      if failures == [],
        do: :ok,
        else: {:error, "#{length(failures)} episodes couldn't be fetched"}
    end
  end
end
