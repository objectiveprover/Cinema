defmodule Cinema.Repo.Migrations.AddKeyframes do
  use Ecto.Migration

  # Where copied video can be cut into segments (see Cinema.Stream.Keyframes).
  def change do
    alter table(:media_files) do
      add :keyframes, {:array, :float}
    end
  end
end
