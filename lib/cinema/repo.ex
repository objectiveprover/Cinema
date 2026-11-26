defmodule Cinema.Repo do
  @moduledoc "The main database, `<media_dir>/cinema.db`."
  use Ecto.Repo, otp_app: :cinema, adapter: Ecto.Adapters.SQLite3

  @impl true
  def init(_context, config),
    do: {:ok, Keyword.put_new_lazy(config, :database, &Cinema.Paths.main_db/0)}
end

defmodule Cinema.MetaRepo do
  @moduledoc """
  Every response from external APIs, `<media_dir>/metadata/metadata.db`.
  Read before any API is called (see `Cinema.Metadata`).
  """
  use Ecto.Repo, otp_app: :cinema, adapter: Ecto.Adapters.SQLite3

  @impl true
  def init(_context, config),
    do: {:ok, Keyword.put_new_lazy(config, :database, &Cinema.Paths.metadata_db/0)}
end
