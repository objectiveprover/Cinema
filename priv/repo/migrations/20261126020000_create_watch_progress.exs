defmodule Cinema.Repo.Migrations.CreateWatchProgress do
  use Ecto.Migration

  # How far a movie or an episode was watched, for the whole household.
  def change do
    create table(:watch_progress, primary_key: false) do
      add :item_type, :string, primary_key: true
      add :item_id, :integer, primary_key: true
      add :position, :float, null: false, default: 0.0
      add :duration, :float
      add :finished, :boolean, null: false, default: false
      add :updated_at, :utc_datetime, null: false
    end

    create index(:watch_progress, [:item_type, :updated_at])
  end
end
