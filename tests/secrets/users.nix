# Throwaway login hashes of "throwaway-test-password", so no test needs the real users/*.hash.
{ lib, ... }:
let
  # Beats the real hashes, but not a test's mkForce.
  throwaway = lib.mkOverride 90 hash;
  hash = "$y$j9T$cmi6dl..BFI0achE2ApqA/$9cnG.vKU46DY/pAXqNGI5A/6bJy3.LI2PiXuvp5luaB";
in
{
  users.users = {
    captain.hashedPassword = throwaway;
    riley.hashedPassword = throwaway;
  };
}
