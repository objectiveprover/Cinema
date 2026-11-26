defmodule Cinema.Housekeeping do
  @moduledoc "Hourly: empty old trash entries and check that every file is still there."
  use Oban.Worker, queue: :metadata, max_attempts: 1

  @impl true
  def perform(_job) do
    Cinema.Trash.expire()
    Cinema.Catalog.Reconcile.run()
    :ok
  end
end
