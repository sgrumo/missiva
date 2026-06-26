defmodule Missiva.Messaging.RecipientMaskTest do
  use ExUnit.Case, async: true

  alias Missiva.Messaging.RecipientMask

  describe "mask/2" do
    test "masks phone numbers keeping the prefix and last two digits" do
      assert RecipientMask.mask(:sms, "+391234567812") == "+39••••••••12"
      assert RecipientMask.mask(:whatsapp, "3331234567") == "33••••••67"
    end

    test "masks short phone numbers entirely" do
      assert RecipientMask.mask(:sms, "1234") == "••••"
    end

    test "masks emails keeping the first character and the domain" do
      assert RecipientMask.mask(:email, "john@mail.com") == "j•••@mail.com"
    end

    test "masks a malformed email defensively" do
      assert RecipientMask.mask(:email, "no-at-sign") == "•••"
    end
  end
end
