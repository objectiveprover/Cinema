defmodule Cinema.Catalog.ShowKind do
  @moduledoc """
  A show's type. Standard is a show as TMDB lists it; an anthology's
  seasons can each come from their own TMDB entry. More types (a spin-off
  shown as a suggested watch, …) are added here.
  """

  @kinds [{"standard", "Standard"}, {"anthology", "Anthology"}]

  @doc "`{value, label}` for every type, the default first."
  def all, do: @kinds

  def default, do: "standard"

  def label(kind), do: Enum.find_value(@kinds, kind, fn {k, l} -> k == kind && l end)

  def valid?(kind), do: Enum.any?(@kinds, fn {k, _} -> k == kind end)
end
