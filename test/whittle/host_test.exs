defmodule Whittle.HostTest do
  use ExUnit.Case, async: true
  alias Whittle.{Host, Models}

  test "a program in priv is passed on by where it is in there, any other as it is" do
    assert Host.in_priv(Path.join(Models.priv(), "engine/serve.sh")) == "priv:engine/serve.sh"
    assert Host.in_priv("/usr/bin/sandbox-exec") == "/usr/bin/sandbox-exec"
    assert Host.in_priv("llama-server") == "llama-server"
  end

  # Packed, the path inside Whittle isn't the Mac's, so until_closed.sh finds it beside itself.
  test "until_closed.sh runs a priv: program from beside itself" do
    port = Host.open(Path.join(Models.priv(), "engine/serve.sh"), ["x", "/bin/echo"])
    assert_receive {^port, {:exit_status, 64}}, 5_000
  end
end
