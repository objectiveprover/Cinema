defmodule Cinema.SettingsTest do
  use Cinema.DataCase

  alias Cinema.Settings

  setup do
    Settings.load()
    on_exit(fn -> :persistent_term.erase({Settings, :cache}) end)
    :ok
  end

  test "every setting has a default" do
    assert Settings.get(:hwaccel) == "auto"
    assert Settings.get(:subtitle_languages) == ["en"]
  end

  test "saved settings are read back, others keep their defaults" do
    assert {:ok, _} = Settings.update(%{"subtitle_languages" => ["EN, ja"], "trash_days" => "7"})
    Settings.load()
    assert Settings.get(:subtitle_languages) == ["en", "ja"]
    assert Settings.get(:trash_days) == 7
    assert Settings.get(:stability_seconds) == 30
  end

  test "invalid values are refused" do
    assert {:error, changeset} = Settings.update(%{"hwaccel" => "magic", "max_sessions" => "0"})
    assert changeset.errors[:hwaccel]
    assert changeset.errors[:max_sessions]
    assert Settings.get(:hwaccel) == "auto"
  end
end
