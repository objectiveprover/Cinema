defmodule Cinema.Catalog.SubtitleFile do
  @moduledoc "A subtitle file next to a video (`path` is relative to the library's directory)."
  use Ecto.Schema

  schema "subtitle_files" do
    belongs_to :file, Cinema.Catalog.MediaFile
    field :path, :string
    field :language, :string
    field :forced, :boolean, default: false
    field :sdh, :boolean, default: false
    field :source, :string
    field :original_name, :string
  end
end
