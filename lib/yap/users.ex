defmodule Yap.Users do
  @moduledoc """
  The Users context.
  """

  import Ecto.Query, warn: false
  require Logger
  alias Yap.{Mailer, Repo}

  alias Yap.Users.{Scope, User, UserToken, UserNotifier}

  ## Database getters

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password) when is_binary(email) do
    user = get_user_by_email(email)

    if User.valid_password?(user, password) do
      user
    end
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id), do: Repo.get!(User, id)

  ## User registration

  @doc """
  Registers a user.

  ## Examples

      iex> register_user(%{field: value})
      {:ok, %User{}}

      iex> register_user(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def register_user(attrs) do
    %User{}
    |> User.email_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Accepts a registration request and emails the next step to the address owner.
  """
  def request_registration(attrs, login_url_fun) do
    changeset = User.email_changeset(%User{}, attrs)

    with {:ok, user} <- Ecto.Changeset.apply_action(changeset, :insert) do
      start_email_task(fn ->
        Repo.insert!(user, on_conflict: :nothing, conflict_target: :email)
        deliver_login_instructions_by_email(user.email, login_url_fun)
      end)
    end
  end

  ## Settings

  @doc """
  Checks whether the user is in sudo mode.

  The user is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(user, minutes \\ -20)

  def sudo_mode?(%User{authenticated_at: ts}, minutes) when is_struct(ts, DateTime) do
    DateTime.after?(ts, DateTime.utc_now() |> DateTime.add(minutes, :minute))
  end

  def sudo_mode?(_user, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}) do
    User.email_changeset(user, attrs)
  end

  @doc """
  Requests an email change without disclosing whether the new address is in use.
  """
  def request_email_change(%Scope{user: user}, attrs, update_url_fun) do
    changeset = User.email_changeset(user, attrs)

    with {:ok, updated_user} <- Ecto.Changeset.apply_action(changeset, :update) do
      start_email_task(fn ->
        taken = from(u in User, where: u.email == ^updated_user.email and u.id != ^user.id)

        if not Repo.exists?(taken) do
          deliver_user_update_email_instructions(updated_user, user.email, update_url_fun)
        end
      end)
    end
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the email is updated and the previous address is notified.
  """
  def update_user_email(user, token) do
    with {:ok, updated_user} <- Repo.transact(fn -> confirm_email_change(user, token) end) do
      previous_email = user.email
      start_email_task(fn -> UserNotifier.deliver_email_changed_notification(previous_email) end)
      {:ok, updated_user}
    end
  end

  defp confirm_email_change(user, token) do
    context = "change:#{user.email}"

    with {:ok, query} <- UserToken.verify_change_email_token_query(token, context),
         %UserToken{sent_to: email} <- Repo.get_by(query, user_id: user.id),
         {:ok, user} <- Repo.update(User.email_changeset(user, %{email: email})),
         {count, _} when count > 0 <- Repo.delete_all(from(UserToken, where: [user_id: ^user.id, context: ^context])) do
      {:ok, user}
    else
      _ -> {:error, :transaction_aborted}
    end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user password.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}) do
    User.password_changeset(user, attrs, hash_password: false)
  end

  @doc """
  Updates the user password.

  Returns a tuple with the updated user, as well as a list of expired tokens.

  ## Examples

      iex> update_user_password(user, %{password: ...})
      {:ok, {%User{}, [...]}}

      iex> update_user_password(user, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  def update_user_password(user, attrs) do
    changeset = User.password_changeset(user, attrs)
    Repo.transact(fn -> update_user_and_delete_all_tokens(changeset) end)
  end

  @doc """
  Changes the signed-in user's password and replaces their sessions atomically.
  Returns the new session token and the revoked tokens to disconnect after commit.
  """
  def update_user_password_and_session(%Scope{user: user}, session_token, attrs) do
    changeset = User.password_changeset(user, attrs)

    Repo.transact(fn ->
      lock_user_sessions(user.id)

      # Hold the authorizing session through the update so a logout or rotation
      # that wins the race prevents this request from replacing it.
      session_query = from t in UserToken.session_query(session_token), where: t.user_id == ^user.id, lock: "FOR UPDATE"

      with %UserToken{} = session <- Repo.one(session_query),
           true <- sudo_mode?(%{user | authenticated_at: session.authenticated_at}),
           {:ok, {updated_user, revoked_tokens}} <- update_user_and_delete_all_tokens(changeset) do
        token = generate_user_session_token(%{updated_user | authenticated_at: DateTime.utc_now()})
        {:ok, {token, revoked_tokens}}
      else
        {:error, _reason} = error -> error
        _ -> {:error, :invalid_session}
      end
    end)
  end

  ## Session

  @doc """
  Issues a browser session after authentication. On same-account reauthentication,
  replace the secret on the existing row so open tabs keep their socket topic.
  """
  def generate_user_session_token(user, previous_token \\ nil)

  def generate_user_session_token(user, nil) do
    session = user |> UserToken.build_session_token() |> Repo.insert!()
    Map.take(session, [:id, :token])
  end

  def generate_user_session_token(user, %{id: id}) do
    query = from t in UserToken, where: t.id == ^id and t.user_id == ^user.id and t.context == "session"

    case rotate_session(query, authenticated_at: DateTime.utc_now(:microsecond)) do
      {:ok, credential} -> credential
      {:error, :invalid_session} -> generate_user_session_token(user)
    end
  end

  @doc "Rotates a valid credential without extending the recent-authentication window."
  def reissue_user_session_token(%Scope{user: user}, credential) do
    query = from t in UserToken.session_query(credential), where: t.user_id == ^user.id
    rotate_session(query, [])
  end

  defp rotate_session(query, changes) do
    secret = UserToken.random_token()
    updates = [token: secret, inserted_at: DateTime.utc_now(:microsecond)] ++ changes

    case Repo.update_all(select(query, [t], t.id), set: updates) do
      {1, [id]} -> {:ok, %{id: id, token: secret}}
      {0, []} -> {:error, :invalid_session}
    end
  end

  @doc "Returns the user and issue time for a valid browser credential."
  def get_user_by_session_token(%{id: _, token: _} = credential) do
    Repo.one(
      from t in UserToken.session_query(credential),
        join: user in assoc(t, :user),
        select: {%{user | authenticated_at: t.authenticated_at}, t.inserted_at}
    )
  end

  def get_user_by_session_token(_), do: nil

  @doc "Identifies a superseded browser cookie so a late login redirect cannot write it back."
  def rotated_session_token?(%{id: id, token: token}) do
    Repo.exists?(from t in UserToken.session_by_id_query(id), where: t.token != ^token)
  end

  def rotated_session_token?(_), do: false

  @doc """
  Gets the user with the given magic link token.
  """
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Logs the user in by magic link.

  There are three cases to consider:

  1. The user has already confirmed their email. They are logged in
     and the magic link is expired.

  2. The user has not confirmed their email and no password is set.
     In this case, the user gets confirmed, logged in, and all tokens -
     including session ones - are expired. In theory, no other tokens
     exist but we delete all of them for best security practices.

  3. The user has not confirmed their email but a password is set.
     This cannot happen in the default implementation but may be the
     source of security pitfalls. See the "Mixing magic link and password registration" section of
     `mix help phx.gen.auth`.
  """
  def login_user_by_magic_link(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token) do
      Repo.transact(fn ->
        # Lock the account first, just as password changes do. After a wait,
        # read the link again to see whether another request consumed it.
        owners = query |> exclude(:select) |> select([t], t.user_id)

        case Repo.one(from u in User, where: u.id in subquery(owners), select: u.id, lock: "FOR UPDATE") do
          nil -> {:error, :not_found}
          _owner_id -> consume_magic_link(Repo.one(query))
        end
      end)
    else
      :error -> {:error, :not_found}
    end
  end

  defp consume_magic_link({%User{confirmed_at: nil, hashed_password: hash}, _token}) when not is_nil(hash) do
    raise """
    magic link log in is not allowed for unconfirmed users with a password set!

    See the "Mixing magic link and password registration" section of `mix help phx.gen.auth`.
    """
  end

  defp consume_magic_link({%User{confirmed_at: nil} = user, _token}) do
    update_user_and_delete_all_tokens(User.confirm_changeset(user))
  end

  defp consume_magic_link({user, token}) do
    Repo.delete!(token)
    {:ok, {user, []}}
  end

  defp consume_magic_link(nil), do: {:error, :not_found}

  @doc ~S"""
  Delivers the update email instructions to the given user.

  ## Examples

      iex> deliver_user_update_email_instructions(user, current_email, &url(~p"/users/settings/confirm-email/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @doc """
  Requests a login email without disclosing whether the address is registered.
  """
  def request_login_instructions(email, login_url_fun) when is_binary(email) do
    start_email_task(fn -> deliver_login_instructions_by_email(email, login_url_fun) end)
  end

  defp deliver_login_instructions_by_email(email, login_url_fun) do
    case get_user_by_email(email) do
      nil -> :ok
      user -> deliver_login_instructions(user, login_url_fun)
    end
  end

  # For requests that could reveal membership, keep both the account lookup
  # and token creation inside the task along with delivery.
  defp start_email_task(fun) do
    if Mailer.enabled?() do
      Task.Supervisor.start_child(Yap.AuthEmailSupervisor, fn ->
        case fun.() do
          {:error, _reason} -> Logger.error("Failed to deliver account email")
          _ -> :ok
        end
      end)
    else
      {:error, :email_unavailable}
    end
  end

  @doc """
  Delivers the magic link login instructions to the given user.
  """
  def deliver_login_instructions(%User{} = user, magic_link_url_fun)
      when is_function(magic_link_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "login")
    Repo.insert!(user_token)
    UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token))
  end

  @doc "Revokes the session ID from a signed browser credential, even if its secret just rotated."
  def revoke_browser_session(id) do
    Repo.delete_all(from t in UserToken, where: t.id == ^id and t.context == "session")
    :ok
  end

  @doc """
  Revokes all sessions for the signed-in user and returns the tokens to disconnect.
  """
  def delete_all_user_session_tokens(%Scope{user: user}) do
    Repo.transact(fn ->
      lock_user_sessions(user.id)

      {_count, sessions} =
        Repo.delete_all(from t in UserToken, where: t.user_id == ^user.id and t.context == "session", select: t)

      {:ok, sessions}
    end)
  end

  ## Token helper

  # Serialize account-wide revocation with password changes and magic-link redemption.
  defp lock_user_sessions(user_id) do
    Repo.one(from(u in User, where: u.id == ^user_id, select: u.id, lock: "FOR UPDATE"))
  end

  defp update_user_and_delete_all_tokens(changeset) do
    with {:ok, user} <- Repo.update(changeset) do
      {_count, tokens} = Repo.delete_all(from(t in UserToken, where: t.user_id == ^user.id, select: t))

      {:ok, {user, tokens}}
    end
  end
end
