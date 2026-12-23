defmodule Yap.UsersTest do
  use Yap.DataCase

  alias Yap.Users

  import Yap.UsersFixtures
  alias Yap.Users.{User, UserToken}

  describe "get_user_by_email/1" do
    test "does not return the user if the email does not exist" do
      refute Users.get_user_by_email("unknown@example.com")
    end

    test "returns the user if the email exists" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Users.get_user_by_email(user.email)
    end
  end

  describe "get_user_by_email_and_password/2" do
    test "does not return the user if the email does not exist" do
      refute Users.get_user_by_email_and_password("unknown@example.com", "hello world!")
    end

    test "does not return the user if the password is not valid" do
      user = user_fixture() |> set_password()
      refute Users.get_user_by_email_and_password(user.email, "invalid")
    end

    test "returns the user if the email and password are valid" do
      %{id: id} = user = user_fixture() |> set_password()

      assert %User{id: ^id} =
               Users.get_user_by_email_and_password(user.email, valid_user_password())
    end
  end

  describe "get_user!/1" do
    test "raises if id is invalid" do
      assert_raise Ecto.NoResultsError, fn ->
        Users.get_user!("11111111-1111-1111-1111-111111111111")
      end
    end

    test "returns the user with the given id" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Users.get_user!(user.id)
    end
  end

  describe "account email requests" do
    test "return while delivery is still pending" do
      scope = user_scope_fixture()
      requester = self()

      url = fn token ->
        send(requester, {:building_url, self()})

        receive do
          :continue -> "/#{token}"
        after
          1000 -> raise "request waited for email delivery"
        end
      end

      for request <- [
            fn -> Users.request_registration(%{email: unique_user_email()}, url) end,
            fn -> Users.request_login_instructions(scope.user.email, url) end,
            fn -> Users.request_email_change(scope, %{email: unique_user_email()}, url) end
          ] do
        assert {:ok, pid} = request.()
        ref = Process.monitor(pid)
        assert_receive {:building_url, ^pid}, 1000
        send(pid, :continue)
        assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1000
      end
    end

    test "skips delivery for an unknown login or a change to another user's address" do
      scope = user_scope_fixture()
      taken = user_fixture()
      absent = unique_user_email()
      requester = self()

      url = fn token ->
        send(requester, :unexpected_link)
        "/#{token}"
      end

      for result <- [
            Users.request_login_instructions(absent, url),
            Users.request_email_change(scope, %{email: taken.email}, url)
          ] do
        assert {:ok, pid} = result
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, reason}, 1000
        assert reason in [:normal, :noproc]
      end

      refute_received :unexpected_link
      refute Users.get_user_by_email(absent)
      refute Repo.get_by(UserToken, user_id: scope.user.id)
    end
  end

  describe "register_user/1" do
    test "requires email to be set" do
      {:error, changeset} = Users.register_user(%{})

      assert %{email: ["can't be blank"]} = errors_on(changeset)
    end

    test "validates email when given" do
      {:error, changeset} = Users.register_user(%{email: "not valid"})

      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
    end

    test "validates maximum values for email for security" do
      too_long = String.duplicate("db", 100)
      {:error, changeset} = Users.register_user(%{email: too_long})
      assert "should be at most 160 character(s)" in errors_on(changeset).email
    end

    test "validates email uniqueness" do
      %{email: email} = user_fixture()
      {:error, changeset} = Users.register_user(%{email: email})
      assert "has already been taken" in errors_on(changeset).email

      # Now try with the uppercased email too, to check that email case is ignored.
      {:error, changeset} = Users.register_user(%{email: String.upcase(email)})
      assert "has already been taken" in errors_on(changeset).email
    end

    test "registers users without password" do
      email = unique_user_email()
      {:ok, user} = Users.register_user(valid_user_attributes(email: email))
      assert user.email == email
      assert is_nil(user.hashed_password)
      assert is_nil(user.confirmed_at)
      assert is_nil(user.password)
    end
  end

  describe "sudo_mode?/2" do
    test "validates the authenticated_at time" do
      now = DateTime.utc_now()

      assert Users.sudo_mode?(%User{authenticated_at: DateTime.utc_now()})
      assert Users.sudo_mode?(%User{authenticated_at: DateTime.add(now, -19, :minute)})
      refute Users.sudo_mode?(%User{authenticated_at: DateTime.add(now, -21, :minute)})

      # minute override
      refute Users.sudo_mode?(
               %User{authenticated_at: DateTime.add(now, -11, :minute)},
               -10
             )

      # not authenticated
      refute Users.sudo_mode?(%User{})
    end
  end

  describe "change_user_email/2" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Users.change_user_email(%User{})
      assert changeset.required == [:email]
    end
  end

  describe "deliver_user_update_email_instructions/3" do
    setup do
      %{user: user_fixture()}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Users.deliver_user_update_email_instructions(user, "current@example.com", url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "change:current@example.com"
    end
  end

  describe "update_user_email/2" do
    setup do
      user = unconfirmed_user_fixture()
      email = unique_user_email()

      token =
        extract_user_token(fn url ->
          Users.deliver_user_update_email_instructions(%{user | email: email}, user.email, url)
        end)

      %{user: user, token: token, email: email}
    end

    test "updates the email with a valid token", %{user: user, token: token, email: email} do
      assert {:ok, %{email: ^email}} = Users.update_user_email(user, token)
      changed_user = Repo.get!(User, user.id)
      assert changed_user.email != user.email
      assert changed_user.email == email
      refute Repo.get_by(UserToken, user_id: user.id)

      previous_email = user.email
      assert_receive {:email, %{subject: "Your sign-in email changed", to: [{_, ^previous_email}]} = notice}, 1000
      refute notice.text_body =~ email
      refute notice.text_body =~ token

      assert {:error, :transaction_aborted} = Users.update_user_email(changed_user, token)
      refute_receive {:email, %{subject: "Your sign-in email changed"}}
    end

    test "does not update email with invalid token", %{user: user} do
      assert Users.update_user_email(user, "oops") ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if user email changed", %{user: user, token: token} do
      assert Users.update_user_email(%{user | email: "current@example.com"}, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if token expired", %{user: user, token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert Users.update_user_email(user, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "change_user_password/2" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Users.change_user_password(%User{})
      assert changeset.required == [:password]
    end

    test "allows fields to be set" do
      changeset =
        Users.change_user_password(
          %User{},
          %{
            "password" => "new valid password"
          }
        )

      assert changeset.valid?
      assert get_change(changeset, :password) == "new valid password"
      assert is_nil(get_change(changeset, :hashed_password))
    end

    test "validates bcrypt's byte limit before submitting a multibyte password" do
      attrs = %{password: String.duplicate("é", 37)}
      changeset = Users.change_user_password(%User{}, attrs)
      assert "should be at most 72 byte(s)" in errors_on(changeset).password
      refute get_change(changeset, :hashed_password)
    end
  end

  describe "update_user_password/2" do
    setup do
      %{user: user_fixture()}
    end

    test "validates password", %{user: user} do
      {:error, changeset} =
        Users.update_user_password(user, %{
          password: "not valid",
          password_confirmation: "another"
        })

      assert %{
               password: ["should be at least 12 character(s)"],
               password_confirmation: ["does not match password"]
             } = errors_on(changeset)
    end

    test "validates maximum values for password for security", %{user: user} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Users.update_user_password(user, %{password: too_long})

      assert "should be at most 72 byte(s)" in errors_on(changeset).password
    end

    test "updates the password", %{user: user} do
      {:ok, {user, expired_tokens}} =
        Users.update_user_password(user, %{
          password: "new valid password"
        })

      assert expired_tokens == []
      assert is_nil(user.password)
      assert Users.get_user_by_email_and_password(user.email, "new valid password")
    end

    test "deletes all tokens for the given user", %{user: user} do
      _ = Users.generate_user_session_token(user)

      {:ok, {_, _}} =
        Users.update_user_password(user, %{
          password: "new valid password"
        })

      refute Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "generate_user_session_token/1" do
    setup do
      %{user: user_fixture()}
    end

    test "generates a token", %{user: user} do
      token = Users.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token)
      assert user_token.context == "session"
      assert user_token.authenticated_at != nil

      # Creating the same token for another user should fail
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%UserToken{
          token: user_token.token,
          user_id: user_fixture().id,
          context: "session"
        })
      end
    end

    test "duplicates the authenticated_at of given user in new token", %{user: user} do
      user = %{user | authenticated_at: DateTime.add(DateTime.utc_now(), -3600)}
      token = Users.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token)
      assert user_token.authenticated_at == user.authenticated_at
      assert DateTime.compare(user_token.inserted_at, user.authenticated_at) == :gt
    end
  end

  describe "get_user_by_session_token/1" do
    setup do
      user = user_fixture()
      token = Users.generate_user_session_token(user)
      %{user: user, token: token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert {session_user, token_inserted_at} = Users.get_user_by_session_token(token)
      assert session_user.id == user.id
      assert session_user.authenticated_at != nil
      assert token_inserted_at != nil
    end

    test "does not return user for invalid token" do
      refute Users.get_user_by_session_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      dt = ~N[2020-01-01 00:00:00]
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: dt, authenticated_at: dt])
      refute Users.get_user_by_session_token(token)
    end
  end

  describe "get_user_by_magic_link_token/1" do
    setup do
      user = user_fixture()
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)
      %{user: user, token: encoded_token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert session_user = Users.get_user_by_magic_link_token(token)
      assert session_user.id == user.id
    end

    test "does not return user for invalid token" do
      refute Users.get_user_by_magic_link_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      refute Users.get_user_by_magic_link_token(token)
    end
  end

  describe "login_user_by_magic_link/1" do
    test "confirms user and expires tokens" do
      user = unconfirmed_user_fixture()
      refute user.confirmed_at
      {encoded_token, hashed_token} = generate_user_magic_link_token(user)

      assert {:ok, {user, [%{token: ^hashed_token}]}} =
               Users.login_user_by_magic_link(encoded_token)

      assert user.confirmed_at
    end

    test "returns user and (deleted) token for confirmed user" do
      user = user_fixture()
      assert user.confirmed_at
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)
      assert {:ok, {^user, []}} = Users.login_user_by_magic_link(encoded_token)
      # one time use only
      assert {:error, :not_found} = Users.login_user_by_magic_link(encoded_token)
    end

    test "raises when unconfirmed user has password set" do
      user = unconfirmed_user_fixture()
      {1, nil} = Repo.update_all(User, set: [hashed_password: "hashed"])
      {encoded_token, _hashed_token} = generate_user_magic_link_token(user)

      assert_raise RuntimeError, ~r/magic link log in is not allowed/, fn ->
        Users.login_user_by_magic_link(encoded_token)
      end
    end
  end

  describe "revoke_browser_session/1" do
    test "same-account reauthentication keeps earlier tabs in the browser session, isolated from other devices" do
      user = user_fixture()
      first = Users.generate_user_session_token(user)
      other_device = Users.generate_user_session_token(user)
      renewed = Users.generate_user_session_token(user, first)
      assert first.id == renewed.id
      assert first.token != renewed.token
      refute Users.get_user_by_session_token(first)
      assert Users.get_user_by_session_token(renewed)
      assert :ok = Users.revoke_browser_session(first.id)
      refute Users.get_user_by_session_token(renewed)
      assert Users.get_user_by_session_token(other_device)
    end

    test "deletes the token" do
      user = user_fixture()
      token = Users.generate_user_session_token(user)
      assert :ok = Users.revoke_browser_session(token.id)
      refute Users.get_user_by_session_token(token)
    end
  end

  test "another account's session cannot authorize a password change" do
    scope = user_scope_fixture()
    other_token = Users.generate_user_session_token(user_fixture())

    assert {:error, :invalid_session} =
             Users.update_user_password_and_session(scope, other_token, %{password: valid_user_password()})

    refute Users.get_user!(scope.user.id).hashed_password
    assert Users.get_user_by_session_token(other_token)
  end

  describe "delete_all_user_session_tokens/1" do
    test "revokes original and reissued sessions, preserving emailed links" do
      scope = user_scope_fixture()
      token = Users.generate_user_session_token(scope.user)
      {:ok, reissued} = Users.reissue_user_session_token(scope, token)
      {login_token, _hash} = generate_user_magic_link_token(scope.user)
      new_email = unique_user_email()

      email_token =
        extract_user_token(fn url ->
          Users.deliver_user_update_email_instructions(%{scope.user | email: new_email}, scope.user.email, url)
        end)

      assert {:ok, tokens} = Users.delete_all_user_session_tokens(scope)
      assert [session] = tokens
      assert session.id == token.id
      assert session.id == reissued.id
      refute Users.get_user_by_session_token(reissued)
      assert {:error, :invalid_session} = Users.reissue_user_session_token(scope, token)
      assert {:ok, []} = Users.delete_all_user_session_tokens(scope)
      assert Users.get_user_by_magic_link_token(login_token)
      assert {:ok, %{email: ^new_email}} = Users.update_user_email(scope.user, email_token)
    end
  end

  describe "deliver_login_instructions/2" do
    setup do
      %{user: unconfirmed_user_fixture()}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Users.deliver_login_instructions(user, url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "login"
    end
  end

  describe "inspect/2 for the User module" do
    test "does not include password" do
      refute inspect(%User{password: "123456"}) =~ "password: \"123456\""
    end
  end
end
