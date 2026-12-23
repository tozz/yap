defmodule YapWeb.AuthConcurrencyTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn
  import Yap.ConcurrentTransactions
  import Yap.UsersFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Yap.{Repo, Users}
  @endpoint YapWeb.Endpoint

  test "a password change waiting behind logout-all cannot change credentials or issue a session" do
    user = committed_user(fn -> user_fixture() |> set_password() end)
    credentials = %{user: %{email: user.email, password: valid_user_password()}}

    {phone, laptop} =
      Sandbox.unboxed_run(Repo, fn ->
        {post(build_conn(), "/users/log-in", credentials), post(build_conn(), "/users/log-in", credentials)}
      end)

    new_password = "another valid password"

    result =
      competing_write(
        fn -> assert redirected_to(delete(recycle(laptop), "/users/log-out-all")) == "/" end,
        fn -> post(recycle(phone), "/users/update-password", %{user: %{password: new_password}}) end
      )

    assert redirected_to(result) == "/users/log-in"

    Sandbox.unboxed_run(Repo, fn ->
      assert Users.get_user_by_email_and_password(user.email, valid_user_password())
      refute Users.get_user_by_email_and_password(user.email, new_password)
      refute Repo.get_by(Users.UserToken, user_id: user.id, context: "session")
    end)
  end

  test "concurrent redemptions of a confirmed account's link log in exactly once" do
    assert_one_redemption(committed_user(&user_fixture/0))
  end

  test "concurrent redemptions of a new account's link confirm and log in exactly once" do
    assert_one_redemption(committed_user(&unconfirmed_user_fixture/0))
  end

  defp assert_one_redemption(user) do
    {link, _hash} = Sandbox.unboxed_run(Repo, fn -> generate_user_magic_link_token(user) end)
    redeem = fn -> post(build_conn(), "/users/log-in", %{user: %{token: link}}) end
    result = competing_write(fn -> assert redirected_to(redeem.()) == "/" end, redeem)

    assert redirected_to(result) == "/users/log-in"
    assert Phoenix.Flash.get(result.assigns.flash, :error) =~ "invalid or it has expired"
    refute get_session(result, :user_token)

    Sandbox.unboxed_run(Repo, fn ->
      assert Users.get_user!(user.id).confirmed_at
      assert Repo.get_by!(Users.UserToken, user_id: user.id, context: "session")
    end)
  end

  defp committed_user(make_user) do
    user = Sandbox.unboxed_run(Repo, make_user)
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete!(user) end) end)
    user
  end
end
