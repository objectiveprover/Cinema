defmodule Cinema.Env do
  @moduledoc """
  The secrets Cinema reads from its environment. Every secret is read through
  this module, and `.env.example` lists exactly these names (a test checks it).
  Values are never logged.
  """

  @vars %{
    tmdb_token: "TMDB_TOKEN",
    opensubtitles_api_key: "OPENSUBTITLES_API_KEY",
    opensubtitles_username: "OPENSUBTITLES_USERNAME",
    opensubtitles_password: "OPENSUBTITLES_PASSWORD",
    secret_key_base: "SECRET_KEY_BASE"
  }

  @doc "The variable names, in no particular order."
  def names, do: Map.values(@vars)

  @doc "The value of a secret, or `nil` when it is unset or empty."
  def get(key) do
    case System.get_env(Map.fetch!(@vars, key)) do
      nil -> nil
      value -> if String.trim(value) == "", do: nil, else: value
    end
  end

  @doc "Whether each secret is set, by variable name (for the Status page)."
  def presence, do: Map.new(@vars, fn {key, name} -> {name, get(key) != nil} end)
end
