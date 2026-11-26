defmodule Cinema.Catalog.Season do
  use Ecto.Schema

  schema "seasons" do
    belongs_to :show, Cinema.Catalog.Show
    field :season_number, :integer
    field :name, :string
    field :overview, :string
    field :air_date, :date
    field :poster_path, :string
    field :episode_count, :integer
    has_many :episodes, Cinema.Catalog.Episode
  end
end
