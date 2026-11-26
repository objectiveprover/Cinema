defmodule Cinema.Metadata.ApiResponse do
  use Ecto.Schema
  import Ecto.Query

  schema "api_responses" do
    field :source, :string
    field :key, :string
    field :path, :string
    field :params, :map
    field :status, :integer
    field :body, :string
    field :fetched_at, :utc_datetime
  end

  def by_key(key), do: from(r in __MODULE__, where: r.key == ^key)
end
