defmodule MissivaWeb.ChannelCase do
  use ExUnit.CaseTemplate

  using do
    quote do
      import Phoenix.ChannelTest
      import MissivaWeb.ChannelCase

      @endpoint MissivaWeb.Endpoint
    end
  end

  setup tags do
    Missiva.DataCase.setup_sandbox(tags)
    :ok
  end
end
