defmodule Cinema.GPUTest do
  use ExUnit.Case, async: true

  alias Cinema.GPU

  # An excerpt of pci.ids, shaped like the real file.
  @ids """
  # List of PCI ID's
  1000  Broadcom / LSI
  \t0001  53c810
  1002  Advanced Micro Devices, Inc. [AMD/ATI]
  \t13c0  Granite Ridge [Radeon Graphics]
  \t731f  Navi 10 [Radeon RX 5600 OEM/5600 XT / 5700/5700 XT]
  \t\t1002 0b36  Reference RX 5700 XT
  \t7340  Navi 14 [Radeon RX 5500/5500M / Pro 5500M]
  1af4  Red Hat, Inc.
  \t1050  Virtio 1.0 GPU
  """

  defp lines, do: String.split(@ids, ~r/(?<=\n)/)

  test "a card is named by its vendor and the name on the box" do
    assert GPU.pci_name(lines(), "1002", "731f") ==
             "AMD Radeon RX 5600 OEM/5600 XT / 5700/5700 XT"

    assert GPU.pci_name(lines(), "1002", "13c0") == "AMD Radeon Graphics"
  end

  test "vendors without a short name keep pci.ids's" do
    assert GPU.pci_name(lines(), "1af4", "1050") == "Red Hat, Inc. Virtio 1.0 GPU"
  end

  test "unlisted cards and vendors have no name" do
    assert GPU.pci_name(lines(), "1002", "ffff") == nil
    assert GPU.pci_name(lines(), "abcd", "0001") == nil
    # A device ID under another vendor doesn't match.
    assert GPU.pci_name(lines(), "1000", "1050") == nil
  end

  test "a uevent file's keys and values" do
    assert GPU.parse_uevent("DRIVER=amdgpu\nPCI_ID=1002:731F\n") ==
             %{"DRIVER" => "amdgpu", "PCI_ID" => "1002:731F"}
  end
end
