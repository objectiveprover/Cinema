defmodule Cinema.Libraries.Library do
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(movies shows)

  schema "libraries" do
    field :name, :string
    field :slug, :string
    field :kind, :string
    field :dir_name, :string
    field :position, :integer, default: 0
    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds

  def changeset(library, attrs) do
    library
    |> cast(attrs, [:name, :kind, :position])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :kind])
    |> validate_length(:name, max: 60)
    |> validate_inclusion(:kind, @kinds)
    |> validate_change(:name, fn :name, name ->
      if Cinema.Naming.sanitize(name) == name and not String.starts_with?(name, "."),
        do: [],
        else: [name: "can't contain / \\ : * ? \" < > | or start with a dot"]
    end)
    |> derive()
    |> validate_exclusion(:dir_name, ["Inbox", "metadata"], message: "is reserved")
    |> unsafe_validate_unique(:name, Cinema.Repo, message: "is already a library's name")
    |> unsafe_validate_unique(:slug, Cinema.Repo,
      message: "is too close to another library's name"
    )
    |> unique_constraint(:name)
    |> unique_constraint(:slug, message: "is too close to another library's name")
    |> unique_constraint(:dir_name)
  end

  defp derive(changeset) do
    case get_change(changeset, :name) do
      nil -> changeset
      name -> changeset |> put_change(:dir_name, name) |> put_change(:slug, slug(name))
    end
  end

  def slug(name) do
    name
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
  end
end
