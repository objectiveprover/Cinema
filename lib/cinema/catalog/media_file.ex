defmodule Cinema.Catalog.MediaFile do
  @moduledoc """
  A video in a library. `role` is `"movie"`, `"episode"` (linked to one or
  more episodes) or `"extra"` (with `extra_kind`). `path` is relative to the
  library's directory; `original_path` is where it was found, relative to the
  Media root, and `original_name` its file name then.

  A video can be split over several files: each is a part (`part_number`,
  from 1) and the parts share `part_group`. An alternate version (another
  cut) has its name in `edition`. `sample_hash` is `Cinema.FS.sample_hash/1`
  of the file, which tells an exact copy from another file of the same title.

  `parts` isn't stored: `Cinema.Catalog.group_versions/1` fills it with every
  part of the video, in order, on the first part (empty for a whole file).
  """
  use Ecto.Schema

  schema "media_files" do
    belongs_to :library, Cinema.Libraries.Library
    field :role, :string
    belongs_to :movie, Cinema.Catalog.Movie
    belongs_to :show, Cinema.Catalog.Show
    field :season_number, :integer
    field :extra_kind, :string
    field :title, :string
    field :path, :string
    field :original_path, :string
    field :original_name, :string
    field :size, :integer
    field :mtime, :integer
    field :duration, :float
    field :width, :integer
    field :height, :integer
    field :video_codec, :string
    field :version_label, :string
    field :edition, :string
    field :part_number, :integer
    field :part_group, :integer
    field :sample_hash, :string
    field :parts, {:array, :any}, virtual: true, default: []
    field :probe, :map
    field :keyframes, {:array, :float}
    field :missing, :boolean, default: false
    field :imported_at, :utc_datetime

    many_to_many :episodes, Cinema.Catalog.Episode,
      join_through: "file_episodes",
      join_keys: [file_id: :id, episode_id: :id]

    has_many :subtitles, Cinema.Catalog.SubtitleFile, foreign_key: :file_id
  end
end
