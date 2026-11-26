defmodule Cinema.MetaRepo.Migrations.CreateMetadata do
  use Ecto.Migration

  def change do
    # Every API response, keyed by source + path + normalized parameters.
    create table(:api_responses) do
      add :source, :string, null: false
      add :key, :string, null: false
      add :path, :string, null: false
      add :params, :map, null: false
      add :status, :integer, null: false
      add :body, :text, null: false
      add :fetched_at, :utc_datetime, null: false
    end

    create unique_index(:api_responses, [:key])

    # Every image file downloaded, by TMDB file path and size.
    create table(:images) do
      add :file_path, :string, null: false
      add :size, :string, null: false
      add :bytes, :integer, null: false
      add :content_type, :string
      add :fetched_at, :utc_datetime, null: false
    end

    create unique_index(:images, [:file_path, :size])
  end
end
