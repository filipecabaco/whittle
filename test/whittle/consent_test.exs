defmodule Whittle.ConsentTest do
  use ExUnit.Case, async: true
  import Bitwise
  alias Whittle.Consent

  @moduletag :tmp_dir
  @token String.duplicate("a", 48)

  defp start(dir, opts \\ []) do
    {:ok, pid} =
      GenServer.start_link(Consent, [file: Path.join(dir, "allowed.json"), key_file: Path.join(dir, "key")] ++ opts)

    pid
  end

  defp key(dir), do: File.read!(Path.join(dir, "key"))

  test "only whoever can read the key can say which Pi to trust", %{tmp_dir: dir} do
    c = start(dir)
    refute Consent.trust("wrong", @token, c)
    refute Consent.trust(nil, @token, c)
    refute Consent.trusted?(@token, c)
    assert Consent.trust(key(dir), @token, c)
    assert Consent.trusted?(@token, c)
    for other <- [nil, "", 1, "short", String.duplicate("b", 48)], do: refute(Consent.trusted?(other, c))
    refute Consent.trust(key(dir), "short", c)
  end

  test "nobody else can read the key, and each run has its own", %{tmp_dir: dir} do
    start(dir)
    first = key(dir)
    assert (File.stat!(Path.join(dir, "key")).mode &&& 0o777) == 0o600
    start(dir)
    refute key(dir) == first
  end

  test "some things are allowed for now, and some always", %{tmp_dir: dir} do
    c = start(dir)
    refute Consent.allowed?("online", c)
    Consent.allow("online", :now, c)
    Consent.allow("a.com", :always, c)
    assert Consent.allowed?("online", c)

    again = start(dir)
    refute Consent.allowed?("online", again)
    assert Consent.allowed?("a.com", again)
    refute Consent.allowed?("b.com", again)
  end
end
