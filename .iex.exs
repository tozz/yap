IEx.configure(
  history_size: 1000,
  inspect: [
    limit: :infinity,
    width: 120,
    charlists: :as_lists,
    pretty: true,
    binaries: :as_strings,
    printable_limit: :infinity
  ],
  colors: [
    enabled: true,
    syntax_colors: [
      atom: :cyan,
      boolean: :blue,
      charlist: :yellow,
      nil: [:magenta, :bright],
      number: :light_yellow,
      string: :green
    ],
    eval_result: :yellow,
    eval_error: [:red, :bright],
    eval_info: :light_blue,
    ls_directory: :cyan,
    ls_device: :yellow,
    doc_code: :green,
    doc_inline_code: [:yellow, :bright],
    doc_headings: [:blue, :bright],
    doc_title: [:blue, :bright]
  ],
  default_prompt:
    "#{IO.ANSI.faint()}%prefix" <>
      "(#{IO.ANSI.reset()}#{IO.ANSI.light_yellow()}%counter#{IO.ANSI.reset()}#{IO.ANSI.faint()})>#{IO.ANSI.reset()}"
)
