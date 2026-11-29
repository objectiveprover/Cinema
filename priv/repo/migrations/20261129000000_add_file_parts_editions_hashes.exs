defmodule Cinema.Repo.Migrations.AddFilePartsEditionsHashes do
  use Ecto.Migration

  # A video split over several files (each a part of one version, sharing
  # `part_group`), an alternate version's name (`edition`: "Extended"), and
  # a hash of a few samples of the file, which tells an exact copy from
  # another file of the same title.
  def change do
    alter table(:media_files) do
      add :part_number, :integer
      add :part_group, :integer
      add :edition, :string
      add :sample_hash, :string
    end

    create index(:media_files, [:size])
    create index(:media_files, [:part_group])
  end
end
