defmodule Cinema.Import.Item do
  @moduledoc """
  One release in a library's inbox: a top-level file or folder.

  * `status`: `waiting`, `processing`, `needs_match`, `duplicate`, `failed`,
    `done` or `discarded`.
  * `files`: what the last run found, one map per video (its path in the
    release, the guess from its name, candidates or the match).
  * `manual`: matches chosen by hand, by video path.
  * `decision`: for a duplicate: `replace`, `keep_both` or `discard`.
  """
  use Ecto.Schema

  @statuses ~w(waiting processing needs_match duplicate failed done discarded)

  schema "import_items" do
    belongs_to :library, Cinema.Libraries.Library
    field :inbox_path, :string
    field :fingerprint, :string
    field :status, :string
    field :files, {:array, :map}, default: []
    field :manual, :map, default: %{}
    field :decision, :string
    field :message, :string
    field :result, :map
    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  @doc "Statuses that wait for the user."
  def held, do: ~w(needs_match duplicate failed)
end
