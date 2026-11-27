defmodule Cinema.GPU do
  @moduledoc """
  Which graphics card a DRM render node (`/dev/dri/renderD128`) is, from
  the kernel's description of the device and the system's PCI ID list.
  """

  @ids ["/usr/share/hwdata/pci.ids", "/usr/share/misc/pci.ids", "/usr/share/pci.ids"]
  @vendors %{"1002" => "AMD", "8086" => "Intel", "10de" => "NVIDIA"}

  @doc """
  The card's name (`AMD Radeon RX 5600 OEM/5600 XT / 5700/5700 XT`), its
  driver when the name isn't listed, or nil when there's no such node.
  Looked up once per device.
  """
  def name(device) do
    key = {__MODULE__, device}

    case :persistent_term.get(key, :unknown) do
      :unknown -> tap(lookup(device), &:persistent_term.put(key, &1))
      name -> name
    end
  end

  defp lookup(device) do
    uevent = Path.join(["/sys/class/drm", Path.basename(device), "device", "uevent"])

    with {:ok, text} <- File.read(uevent),
         %{"PCI_ID" => id} = info <- parse_uevent(text),
         [vendor, product] <- String.split(String.downcase(id), ":") do
      listed =
        Enum.find_value(@ids, fn path ->
          File.exists?(path) && pci_name(File.stream!(path), vendor, product)
        end)

      listed || info["DRIVER"]
    else
      _ -> nil
    end
  end

  @doc "`KEY=value` lines of a sysfs `uevent` file as a map (pure)."
  def parse_uevent(text) do
    for line <- String.split(text, "\n", trim: true),
        [key, value] <- [String.split(line, "=", parts: 2)],
        into: %{},
        do: {key, value}
  end

  @doc """
  A card's name from the lines of a `pci.ids` file, given lowercase hex
  vendor and device IDs; nil when it isn't listed (pure).
  """
  def pci_name(lines, vendor, product) do
    lines
    |> Stream.map(&String.trim_trailing(&1, "\n"))
    |> Enum.reduce_while(:searching, fn line, state ->
      case {state, line} do
        {:searching, ^vendor <> "  " <> name} ->
          {:cont, {:vendor, name}}

        {{:vendor, vendor_name}, "\t" <> rest} ->
          case String.split(rest, "  ", parts: 2) do
            [^product, name] -> {:halt, {:found, vendor_name, name}}
            _ -> {:cont, state}
          end

        # The vendor's section ends at the next unindented line.
        {{:vendor, _}, "#" <> _} ->
          {:cont, state}

        {{:vendor, _}, ""} ->
          {:cont, state}

        {{:vendor, _}, _} ->
          {:halt, nil}

        _ ->
          {:cont, state}
      end
    end)
    |> case do
      {:found, vendor_name, name} -> "#{Map.get(@vendors, vendor, vendor_name)} #{model(name)}"
      _ -> nil
    end
  end

  # `Navi 10 [Radeon RX 5600 OEM/5600 XT / 5700/5700 XT]`: the part in
  # brackets is the name on the box.
  defp model(name) do
    case Regex.run(~r/\[([^\]]+)\]\s*$/, name) do
      [_, marketed] -> marketed
      nil -> name
    end
  end
end
