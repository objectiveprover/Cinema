defmodule Cinema.Repo.Migrations.AddShowKindAndSeasonSources do
  use Ecto.Migration

  # A show's type (see Cinema.Catalog.ShowKind), and the seasons whose data
  # comes from another TMDB entry (an anthology's season TMDB lists as a
  # show of its own).
  def change do
    alter table(:shows) do
      add :kind, :string, null: false, default: "standard"
    end

    create table(:season_sources) do
      add :show_id, references(:shows, on_delete: :delete_all), null: false
      add :season_number, :integer, null: false
      add :tmdb_id, :integer, null: false
      add :tmdb_season, :integer, null: false
      add :name, :string
    end

    create unique_index(:season_sources, [:show_id, :season_number])
    create index(:season_sources, [:tmdb_id])
  end
end
