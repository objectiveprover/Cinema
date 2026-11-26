defmodule Cinema.Repo.Migrations.CreateLibrary do
  use Ecto.Migration

  def change do
    create table(:settings, primary_key: false) do
      add :key, :string, primary_key: true
      add :value, :map, null: false
    end

    create table(:libraries) do
      add :name, :string, null: false
      add :slug, :string, null: false
      add :kind, :string, null: false
      add :dir_name, :string, null: false
      add :position, :integer, null: false, default: 0
      timestamps(type: :utc_datetime)
    end

    create unique_index(:libraries, [:name])
    create unique_index(:libraries, [:slug])
    create unique_index(:libraries, [:dir_name])

    # Display fields only; the full TMDB data stays in metadata.db.
    create table(:movies) do
      add :library_id, references(:libraries, on_delete: :delete_all), null: false
      add :tmdb_id, :integer, null: false
      add :title, :string, null: false
      add :original_title, :string
      add :sort_title, :string, null: false
      add :year, :integer
      add :release_date, :date
      add :overview, :text
      add :tagline, :text
      add :runtime, :integer
      add :certification, :string
      add :vote_average, :float
      add :genres, {:array, :string}, null: false, default: []
      add :cast, {:array, :map}, null: false, default: []
      add :crew, {:array, :map}, null: false, default: []
      add :poster_path, :string
      add :backdrop_path, :string
      add :logo_path, :string
      add :imdb_id, :string
      add :dir_path, :string, null: false
      add :added_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:movies, [:library_id, :tmdb_id])
    create index(:movies, [:library_id, :added_at])

    create table(:shows) do
      add :library_id, references(:libraries, on_delete: :delete_all), null: false
      add :tmdb_id, :integer, null: false
      add :name, :string, null: false
      add :original_name, :string
      add :sort_name, :string, null: false
      add :year, :integer
      add :first_air_date, :date
      add :last_air_date, :date
      add :status, :string
      add :overview, :text
      add :tagline, :text
      add :certification, :string
      add :vote_average, :float
      add :genres, {:array, :string}, null: false, default: []
      add :cast, {:array, :map}, null: false, default: []
      add :crew, {:array, :map}, null: false, default: []
      add :poster_path, :string
      add :backdrop_path, :string
      add :logo_path, :string
      add :imdb_id, :string
      add :dir_path, :string, null: false
      add :added_at, :utc_datetime, null: false
      add :last_added_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:shows, [:library_id, :tmdb_id])
    create index(:shows, [:library_id, :last_added_at])

    create table(:seasons) do
      add :show_id, references(:shows, on_delete: :delete_all), null: false
      add :season_number, :integer, null: false
      add :name, :string
      add :overview, :text
      add :air_date, :date
      add :poster_path, :string
      add :episode_count, :integer
    end

    create unique_index(:seasons, [:show_id, :season_number])

    # Every episode TMDB lists, whether or not there's a file for it.
    create table(:episodes) do
      add :show_id, references(:shows, on_delete: :delete_all), null: false
      add :season_id, references(:seasons, on_delete: :delete_all), null: false
      add :season_number, :integer, null: false
      add :episode_number, :integer, null: false
      add :name, :string
      add :overview, :text
      add :air_date, :date
      add :runtime, :integer
      add :still_path, :string
      add :vote_average, :float
    end

    create unique_index(:episodes, [:show_id, :season_number, :episode_number])

    # A video in a library: a movie, (one or more) episodes, or an extra.
    # `path` is relative to the library's directory.
    create table(:media_files) do
      add :library_id, references(:libraries, on_delete: :delete_all), null: false
      add :role, :string, null: false
      add :movie_id, references(:movies, on_delete: :delete_all)
      add :show_id, references(:shows, on_delete: :delete_all)
      add :season_number, :integer
      add :extra_kind, :string
      add :title, :string
      add :path, :string, null: false
      add :original_path, :string, null: false
      add :original_name, :string, null: false
      add :size, :integer, null: false
      add :mtime, :integer, null: false
      add :duration, :float
      add :width, :integer
      add :height, :integer
      add :video_codec, :string
      add :version_label, :string
      add :probe, :map
      add :missing, :boolean, null: false, default: false
      add :imported_at, :utc_datetime, null: false
    end

    create unique_index(:media_files, [:library_id, :path])
    create index(:media_files, [:movie_id])
    create index(:media_files, [:show_id])

    create table(:file_episodes, primary_key: false) do
      add :file_id, references(:media_files, on_delete: :delete_all), primary_key: true
      add :episode_id, references(:episodes, on_delete: :delete_all), primary_key: true
    end

    create index(:file_episodes, [:episode_id])

    create table(:subtitle_files) do
      add :file_id, references(:media_files, on_delete: :delete_all), null: false
      add :path, :string, null: false
      add :language, :string
      add :forced, :boolean, null: false, default: false
      add :sdh, :boolean, null: false, default: false
      add :source, :string, null: false
      add :original_name, :string
    end

    create index(:subtitle_files, [:file_id])

    # One release (a top-level file or folder in a library's inbox).
    create table(:import_items) do
      add :library_id, references(:libraries, on_delete: :delete_all), null: false
      add :inbox_path, :string, null: false
      add :fingerprint, :string, null: false
      add :status, :string, null: false
      add :files, {:array, :map}, null: false, default: []
      add :manual, :map, null: false, default: %{}
      add :decision, :string
      add :message, :text
      add :result, :map
      timestamps(type: :utc_datetime)
    end

    create index(:import_items, [:library_id, :inbox_path])
    create index(:import_items, [:status])
  end
end
