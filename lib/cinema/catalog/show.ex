defmodule Cinema.Catalog.Show do
  use Ecto.Schema

  schema "shows" do
    belongs_to :library, Cinema.Libraries.Library
    field :tmdb_id, :integer
    field :name, :string
    field :original_name, :string
    field :sort_name, :string
    field :year, :integer
    field :first_air_date, :date
    field :last_air_date, :date
    field :status, :string
    field :overview, :string
    field :tagline, :string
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
    # See Cinema.Catalog.ShowKind; set by the user, never by a refresh.
    field :kind, :string, default: "standard"
    field :added_at, :utc_datetime
    field :last_added_at, :utc_datetime
    has_many :seasons, Cinema.Catalog.Season
    has_many :episodes, Cinema.Catalog.Episode
    has_many :files, Cinema.Catalog.MediaFile
    timestamps(type: :utc_datetime)
  end

  def metadata_fields,
    do:
      ~w(name original_name sort_name year first_air_date last_air_date status overview tagline
           certification vote_average genres cast crew poster_path backdrop_path logo_path imdb_id)a
end
