defmodule Cinema.Catalog.Episode do
  use Ecto.Schema

  schema "episodes" do
    belongs_to :show, Cinema.Catalog.Show
    belongs_to :season, Cinema.Catalog.Season
    field :season_number, :integer
    field :episode_number, :integer
    field :name, :string
    field :overview, :string
    field :air_date, :date
    field :runtime, :integer
    field :still_path, :string
    field :vote_average, :float

    many_to_many :files, Cinema.Catalog.MediaFile,
      join_through: "file_episodes",
      join_keys: [episode_id: :id, file_id: :id]
  end
end
