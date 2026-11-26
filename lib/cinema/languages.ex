defmodule Cinema.Languages do
  @moduledoc """
  Language codes as they appear in file names and track tags (`en`, `eng`,
  `English`), normalized to ISO 639-1 (pure).
  """

  # {639-1, 639-2 codes, English name, other names}
  @languages [
    {"en", ~w(eng), "English", []},
    {"es", ~w(spa), "Spanish", ~w(español espanol castellano latino)},
    {"fr", ~w(fre fra), "French", ~w(français francais)},
    {"de", ~w(ger deu), "German", ~w(deutsch)},
    {"it", ~w(ita), "Italian", ~w(italiano)},
    {"pt", ~w(por), "Portuguese", ~w(português portugues brazilian ptbr pt-br)},
    {"nl", ~w(dut nld), "Dutch", ~w(nederlands)},
    {"sv", ~w(swe), "Swedish", ~w(svenska)},
    {"no", ~w(nor nob nno), "Norwegian", ~w(norsk)},
    {"da", ~w(dan), "Danish", ~w(dansk)},
    {"fi", ~w(fin), "Finnish", ~w(suomi)},
    {"pl", ~w(pol), "Polish", ~w(polski)},
    {"cs", ~w(cze ces), "Czech", []},
    {"hu", ~w(hun), "Hungarian", []},
    {"ro", ~w(rum ron), "Romanian", []},
    {"el", ~w(gre ell), "Greek", []},
    {"tr", ~w(tur), "Turkish", []},
    {"ru", ~w(rus), "Russian", []},
    {"uk", ~w(ukr), "Ukrainian", []},
    {"ar", ~w(ara), "Arabic", []},
    {"he", ~w(heb), "Hebrew", []},
    {"hi", ~w(hin), "Hindi", []},
    {"ja", ~w(jpn), "Japanese", []},
    {"ko", ~w(kor), "Korean", []},
    {"zh", ~w(chi zho), "Chinese", ~w(mandarin cantonese chs cht)},
    {"th", ~w(tha), "Thai", []},
    {"vi", ~w(vie), "Vietnamese", []},
    {"id", ~w(ind), "Indonesian", []},
    {"ca", ~w(cat), "Catalan", []},
    {"hr", ~w(hrv), "Croatian", []},
    {"sr", ~w(srp scc), "Serbian", []},
    {"bg", ~w(bul), "Bulgarian", []}
  ]

  @lookup for {code, codes, name, others} <- @languages,
              alias <- [code, String.downcase(name) | codes ++ others],
              into: %{},
              do: {alias, code}

  @names Map.new(@languages, fn {code, _, name, _} -> {code, name} end)

  @doc "The ISO 639-1 code for a code or name, or nil."
  def code(nil), do: nil
  def code(text), do: Map.get(@lookup, String.downcase(text))

  @doc "The English name for a code (any form), or the input when unknown."
  def name(text), do: Map.get(@names, code(text) || "", text)
end
