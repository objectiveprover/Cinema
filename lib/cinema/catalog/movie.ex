defmodule Cinema.Catalog.Movie do
  use Ecto.Schema

  schema "movies" do
    belongs_to :library, Cinema.Libraries.Library
    field :tmdb_id, :integer
    field :title, :string
    field :original_title, :string
    field :sort_title, :string
    field :year, :integer
    field :release_date, :date
    field :overview, :string
    field :tagline, :string
    field :runtime, :integer
    field :certification, :string
    field :vote_average, :float
    field :genres, {:array, :string}, default: []
    field :cast, {:array, :map}, default: []
    field :crew, {:array, :map}, default: []
    field :poster_path, :string
    field :backdrop_path, :string
    field :logo_path, :string
    field :imdb_id, :string
    field :dir_path, :string
    field :added_at, :utc_datetime
    has_many :files, Cinema.Catalog.MediaFile
    timestamps(type: :utc_datetime)
  end

  @doc "Fields set from TMDB data (everything but ids, paths and dates added)."
  def metadata_fields,
    do:
      ~w(title original_title sort_title year release_date overview tagline runtime certification
           vote_average genres cast crew poster_path backdrop_path logo_path imdb_id)a
end
