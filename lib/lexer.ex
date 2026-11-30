defmodule Elil.Lexer do
  require Elil.Utils
  import Elil.Utils
  require Elil.Globals
  alias Elil.Utils.SourceLocation
  import Elil.Logger
  use GenServer

  defstruct [:file_path, :context, :current_token]

  defmodule Context do
    @enforce_keys [
      :src_rest,
      :total_newlines,
      :chars_since_last_newline,
      :skip_comments
    ]
    defstruct [
      :src_rest,
      :total_newlines,
      :chars_since_last_newline,
      :skip_comments,
      :file_path
    ]

    def current_column(%Context{chars_since_last_newline: col}), do: col + 1
    def current_row(%Context{total_newlines: nl}), do: nl + 1

    def location(%Context{} = context) do
      %SourceLocation{
        row: current_row(context),
        col: current_column(context),
        file_path: context.file_path
      }
    end
  end

  defmodule Token do
    @enforce_keys [:token, :value, :source_location]
    defstruct [
      :token,
      :value,
      :source_location
    ]

    @compile {:inline,
              eof: 0,
              let: 0,
              ass: 0,
              deffn: 0,
              cond_if: 0,
              lt: 0,
              lte: 0,
              gt: 0,
              gte: 0,
              eq: 0,
              negate: 0,
              oparen: 0,
              cparen: 0,
              obrack: 0,
              cbrack: 0,
              ident: 0,
              dqstr: 0,
              int: 0,
              cmt: 0,
              colon: 0,
              bool_true: 0,
              bool_false: 0}
    def eof(), do: :eof
    def cmt(), do: :cmt
    def oparen(), do: :oparen
    def cparen(), do: :cparen
    def obrack(), do: :obrack
    def cbrack(), do: :cbrack
    def dqstr(), do: :dqstr
    def colon(), do: :colon
    def int(), do: :int
    def bool_true(), do: :bool_true
    def bool_false(), do: :bool_false
    def ident(), do: :ident
    def let(), do: :let
    def glet(), do: :glet
    def ass(), do: :ass
    def gass(), do: :gass
    def deffn(), do: :deffn
    def cond_if(), do: :cond_if
    def lt(), do: :lt
    def lte(), do: :lte
    def gt(), do: :gt
    def gte(), do: :gte
    def eq(), do: :eq
    def negate(), do: :negate
  end

  def lex_entire_file(file) do
    case File.exists?(file) do
      true ->
        {:ok, fd} = File.open(file)
        contents = IO.read(fd, :eof)
        lex_entire_file(contents, file)

      false ->
        lex_entire_file(file, "eval()")
    end
  end

  def lex_entire_file(file, file_path, cb \\ nil) do
    {:ok, pid} =
      GenServer.start_link(__MODULE__, {file_path, file}, hibernate_after: 100)

    list = do_lex_entire_file(pid, cb, [])
    GenServer.stop(pid)
    list
  end

  defp do_lex_entire_file(pid, cb, result) when is_pid(pid) do
    s = shift(pid)

    if !is_nil(cb) and is_function(cb, 1) do
      then(s, cb)
    end

    case s do
      %Token{token: :eof} -> Enum.reverse(result)
      %Token{} = l -> do_lex_entire_file(pid, cb, [l | result])
    end
  end

  def current(pid) when is_pid(pid) do
    GenServer.call(pid, {:get_current_token})
  end

  def shift(pid, amount \\ 1) when is_pid(pid) do
    GenServer.call(pid, {:shift_token, amount})
  end

  def get_file_path(pid) when is_pid(pid) do
    GenServer.call(pid, {:file_path})
  end

  def start_link(default) when is_binary(default) do
    GenServer.start_link(__MODULE__, default)
  end

  def init({file_path, contents})
      when is_binary(file_path) and is_binary(contents) do
    # Default to skipping comments = true
    init({file_path, contents, true})
  end

  @impl true
  def init({file_path, contents, skip_comments})
      when is_binary(file_path) and is_binary(contents) do
    context = %Context{
      src_rest: contents,
      total_newlines: 0,
      chars_since_last_newline: 0,
      skip_comments: skip_comments,
      file_path: file_path
    }

    {:ok,
     %__MODULE__{file_path: file_path, context: context, current_token: nil}}
  end

  @impl true
  def handle_call({:shift_token, amount}, _from, %__MODULE__{} = lexer_state)
      when is_integer(amount) do
    {:ok, %Context{} = context, %Elil.Lexer.Token{} = lexer} =
      do_lex(lexer_state.context)

    {:reply, lexer,
     %__MODULE__{lexer_state | context: context, current_token: lexer}}
  end

  @impl true
  def handle_call({:get_current_token}, _from, %__MODULE__{} = lexer_state) do
    {:reply, lexer_state.current_token, lexer_state}
  end

  @impl true
  def handle_call({:file_path}, _from, %__MODULE__{} = lexer_state) do
    {:reply, lexer_state.file_path, lexer_state}
  end

  @impl true
  def handle_cast(_request, state) do
    {:noreply, state}
  end

  defguardp valid_identifier_char(char)
            when char in ?A..?Z or char in ?a..?z or
                   char in [?_, ?-, ??, ?æ, ?ø, ?å, ?Æ, ?Ø, ?Å]

  defguardp is_token_delimiter(char)
            when is_whitespace(char) or
                   char in [?(, ?), ?", ?:]

  defp do_lex(%Context{src_rest: rest} = context) when rest === "" do
    return_lex({Token.eof(), nil}, context, [])
  end

  defp do_lex(%Context{src_rest: <<char, rest::binary>>} = context)
       when char in [?\s, ?\t] do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 1
    ]

    continue_lex(context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"\r\n", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: 0,
      total_newlines: context.total_newlines + 1
    ]

    continue_lex(context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"\n", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: 0,
      total_newlines: context.total_newlines + 1
    ]

    continue_lex(context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"(", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 1
    ]

    return_lex({Token.oparen(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<")", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 1
    ]

    return_lex({Token.cparen(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"[", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 1
    ]

    return_lex({Token.obrack(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"]", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 1
    ]

    return_lex({Token.cbrack(), nil}, context, context_updates)
  end

  # int
  defp do_lex(%Context{src_rest: <<char, _rest::binary>>} = context)
       when is_numeric(char) do
    {value, rest} = parse_integer(context)

    context_updates = [
      src_rest: rest,
      chars_since_last_newline:
        context.chars_since_last_newline + String.length(value)
    ]

    # TODO: store the value as an actual integer, instead of string?
    return_lex({Token.int(), value}, context, context_updates)
  end

  # cmt
  defp do_lex(%Context{src_rest: <<";", rest::binary>>} = context) do
    {value, rest} = parse_comment(rest)

    context_updates = [
      src_rest: rest,
      # one more for the semi-colon
      chars_since_last_newline:
        context.chars_since_last_newline + String.length(value) + 1
    ]

    if context.skip_comments do
      continue_lex(context, context_updates)
    else
      return_lex({Token.cmt(), value}, context, context_updates)
    end
  end

  # dqstr
  defp do_lex(%Context{src_rest: <<"\"", rest::binary>>} = context) do
    case parse_dqstr(rest) do
      # TODO: @see error logging paragraph in todo.txt. We are not able to provide location in file for these errors as of now
      {:error, msg} ->
        error_log_and_die(msg)

      {str, rest, count} ->
        context_updates = [
          src_rest: rest,
          # +2 for the opening and closing quotes
          chars_since_last_newline: count + 2
        ]

        return_lex({Token.dqstr(), str}, context, context_updates)
    end
  end

  defp do_lex(%Context{src_rest: <<":", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 1
    ]

    return_lex({Token.colon(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"true", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 4
    ]

    return_lex({Token.bool_true(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"false", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 5
    ]

    return_lex({Token.bool_false(), false}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"not", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 3
    ]

    return_lex({Token.negate(), nil}, context, context_updates)
  end

  defp do_lex(
         %Context{
           src_rest: <<v1::binary-size(1), v2::binary-size(1), rest::binary>>
         } = context
       )
       when Elil.Globals.is_boolean_operator_s(v1 <> v2) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 2
    ]

    return_lex({String.to_atom(v1 <> v2), nil}, context, context_updates)
  end

  defp do_lex(
         %Context{
           src_rest:
             <<v1::binary-size(1), v2::binary-size(1), v3::binary-size(1),
               rest::binary>>
         } = context
       )
       when Elil.Globals.is_boolean_operator_s(v1 <> v2 <> v3) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 3
    ]

    return_lex({String.to_atom(v1 <> v2 <> v3), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"if", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 2
    ]

    return_lex({Token.cond_if(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"deffn", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 5
    ]

    return_lex({Token.deffn(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"ass", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 3
    ]

    return_lex({Token.ass(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"gass", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 4
    ]

    return_lex({Token.gass(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"let", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 3
    ]

    return_lex({Token.let(), nil}, context, context_updates)
  end

  defp do_lex(%Context{src_rest: <<"glet", rest::binary>>} = context) do
    context_updates = [
      src_rest: rest,
      chars_since_last_newline: context.chars_since_last_newline + 4
    ]

    return_lex({Token.glet(), nil}, context, context_updates)
  end

  # identifier base case
  defp do_lex(%Context{} = context) do
    {value, rest} =
      case parse_identifier(context) do
        {:ok, value, rest} ->
          {value, rest}

        {:error, msg} ->
          error_log_and_die(Context.location(context), msg)
      end

    context_updates = [
      src_rest: rest,
      chars_since_last_newline:
        context.chars_since_last_newline + String.length(value)
    ]

    return_lex({Token.ident(), value}, context, context_updates)
  end

  # Used in the whitespace and comment cases, where we still want to update
  # the context with row and col, but not return an actual token.
  defp continue_lex(%Context{} = context, context_updates)
       when is_list(context_updates) do
    do_lex(struct!(context, context_updates))
  end

  defp return_lex({token, value}, %Context{} = context, context_updates)
       when is_list(context_updates) and is_atom(token) do
    lexer =
      struct!(Token,
        token: token,
        value: value,
        source_location: Context.location(context)
      )

    {:ok, struct!(context, context_updates), lexer}
  end

  defp parse_identifier(%Context{src_rest: rest}), do: do_parse_identifier(rest)

  defp do_parse_identifier(context, result \\ [])

  defp do_parse_identifier(<<char, _rest::binary>>, _result)
       when not valid_identifier_char(char) and not is_token_delimiter(char) do
    {:error, "unknown identifier char: \"#{to_string([char])}\""}
  end

  defp do_parse_identifier(<<char, rest::binary>>, result)
       when valid_identifier_char(char) do
    do_parse_identifier(rest, [char | result])
  end

  defp do_parse_identifier(rest, result) do
    result =
      result
      |> Enum.reverse()
      |> List.to_string()

    {:ok, result, rest}
  end

  defp parse_integer(context, result \\ [])

  defp parse_integer(%Context{src_rest: rest}, result),
    do: parse_integer(rest, result)

  defp parse_integer(<<char, rest::binary>>, result) when char in ?0..?9 do
    parse_integer(rest, [char | result])
  end

  defp parse_integer(rest, result) do
    result
    |> Enum.reverse()
    |> List.to_string()
    |> then(&{&1, rest})
  end

  defp parse_comment(str, result \\ []) do
    case str do
      <<?\n, rest::binary>> ->
        return_comment("\n" <> rest, result)

      <<?\r, ?\n, rest::binary>> ->
        return_comment("\r\n" <> rest, result)

      <<c, rest::binary>> ->
        parse_comment(rest, [c | result])
    end
  end

  @compile {:inline, return_comment: 2}
  defp return_comment(rest, result) do
    result
    |> Enum.reverse()
    |> List.to_string()
    |> then(&{&1, rest})
  end

  defp parse_dqstr(str, result \\ [], count \\ 0)

  defp parse_dqstr(str, result, count) do
    case str do
      <<?\n, _rest::binary>> ->
        {:error, "multi-line strings are not supported yet™"}

      <<?\r, ?\n, _rest::binary>> ->
        {:error, "multi-line strings are not supported yet™"}

      <<?\\, c, rest::binary>> ->
        # TODO: idk if we should handle all of them ¯\_(ツ)_/¯
        #  \0 - Null byte
        #  \a - Bell
        #  \b - Backspace
        #  \t - Horizontal tab
        #  \n - Line feed (New lines)
        #  \v - Vertical tab
        #  \f - Form feed
        #  \r - Carriage return
        #  \e - Command Escape
        #  \s - Space
        #  \# - Returns the # character itself, skipping interpolation
        #  \\ - Single backslash
        #  \xNN - A byte represented by the hexadecimal NN
        #  \uNNNN - A Unicode code point represented by NNNN
        #  \u{NNNNNN} - A Unicode code point represented by NNNNNN

        {c, c_count} =
          case c do
            ?n -> {?\n, 2}
            ?t -> {?\t, 2}
            ?r -> {?\r, 2}
            _ -> {c, 1}
          end

        parse_dqstr(rest, [c | result], count + c_count)

      <<?", rest::binary>> ->
        result
        |> Enum.reverse()
        # |> List.to_string()
        |> then(&{&1, rest, count})

      <<c, rest::binary>> ->
        parse_dqstr(rest, [c | result], count + 1)

      _ ->
        {:error, "end of string not found"}
    end
  end
end
