defmodule Cinema.Metadata.Image do
  use Ecto.Schema

  schema "images" do
    field :file_path, :string
    field :size, :string
    field :bytes, :integer
    field :content_type, :string
    field :fetched_at, :utc_datetime
  end
end
