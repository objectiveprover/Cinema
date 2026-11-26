defmodule Cinema.Import.Job do
  @moduledoc "Runs the import of one release (one at a time: they move files)."
  use Oban.Worker,
    queue: :import,
    max_attempts: 1,
    unique: [keys: [:item_id], states: [:available, :scheduled, :executing]]

  @impl true
  def perform(%Oban.Job{args: %{"item_id" => id}}) do
    case Cinema.Repo.get(Cinema.Import.Item, id) do
      nil ->
        :ok

      item ->
        Cinema.Import.Run.run(item)
        :ok
    end
  end
end
