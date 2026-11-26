defmodule Cinema.Settings.Row do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  schema "settings" do
    field :value, :map
  end
end

defmodule Cinema.Settings do
  @moduledoc """
  Settings edited on the Config page, stored in `cinema.db`. Each has a
  default, so a setting nobody changed is never missing. Reads come from a
  cache that every write refreshes; changes are broadcast on `"settings"`.
  """
  import Ecto.Changeset, except: [change: 1, change: 2]
  alias Cinema.Repo

  @schema %{
    audio_languages: {{:array, :string}, ["en"]},
    subtitle_languages: {{:array, :string}, ["en"]},
    hwaccel: {:string, "auto"},
    hwaccel_device: {:string, "/dev/dri/renderD128"},
    max_sessions: {:integer, 4},
    rescan_minutes: {:integer, 60},
    stability_seconds: {:integer, 30},
    trash_days: {:integer, 30},
    autoplay_seconds: {:integer, 10},
    ffmpeg_path: {:string, "ffmpeg"},
    ffprobe_path: {:string, "ffprobe"}
  }

  @types Map.new(@schema, fn {k, {type, _}} -> {k, type} end)
  @defaults Map.new(@schema, fn {k, {_, default}} -> {k, default} end)
  @cache {__MODULE__, :cache}

  def defaults, do: @defaults
  def keys, do: Map.keys(@schema)

  @doc "Every setting, defaults filled in."
  def all do
    case :persistent_term.get(@cache, nil) do
      nil -> load()
      settings -> settings
    end
  end

  def get(key) when is_map_key(@schema, key), do: Map.fetch!(all(), key)

  @doc "Reads the settings from the database into the cache."
  def load do
    stored =
      Repo.all(Cinema.Settings.Row)
      |> Enum.flat_map(fn %{key: key, value: %{"v" => value}} ->
        case Enum.find(keys(), &(Atom.to_string(&1) == key)) do
          nil -> []
          atom -> [{atom, value}]
        end
      end)
      |> Map.new()

    settings = Map.merge(@defaults, stored)
    :persistent_term.put(@cache, settings)
    settings
  end

  @doc "A changeset of the current settings, for forms."
  def change(attrs \\ %{}) do
    {all(), @types}
    |> cast(attrs, keys())
    |> update_change(:audio_languages, &languages/1)
    |> update_change(:subtitle_languages, &languages/1)
    |> validate_inclusion(:hwaccel, ~w(auto vaapi qsv none))
    |> validate_number(:max_sessions, greater_than: 0, less_than_or_equal_to: 32)
    |> validate_number(:rescan_minutes, greater_than_or_equal_to: 5)
    |> validate_number(:stability_seconds, greater_than_or_equal_to: 5)
    |> validate_number(:trash_days, greater_than_or_equal_to: 1)
    |> validate_number(:autoplay_seconds, greater_than_or_equal_to: 0, less_than_or_equal_to: 60)
    |> validate_required([:hwaccel, :ffmpeg_path, :ffprobe_path])
  end

  defp languages(list) do
    list
    |> Enum.flat_map(&String.split(&1, ~r/[\s,]+/, trim: true))
    |> Enum.map(&String.downcase/1)
    |> Enum.uniq()
  end

  @doc "Saves valid changes and broadcasts the new settings."
  def update(attrs) do
    changeset = change(attrs)

    with {:ok, settings} <- apply_action(changeset, :update) do
      now_changed = changeset.changes

      Repo.transaction(fn ->
        for {key, value} <- now_changed do
          Repo.insert!(%Cinema.Settings.Row{key: Atom.to_string(key), value: %{"v" => value}},
            on_conflict: {:replace, [:value]},
            conflict_target: :key
          )
        end
      end)

      :persistent_term.put(@cache, settings)
      Phoenix.PubSub.broadcast(Cinema.PubSub, "settings", {:settings, settings})
      {:ok, settings}
    end
  end
end
