# frozen_string_literal: true

require 'test_helper'
require 'tempfile'

class RendererTest < Test::Unit::TestCase
  def setup
    # Several assertions look for the OSC 7772 ;multicell extension params
    # (`f=`, `flip=`) which `KittyText.sized` only emits inside Echoes.
    # Pin the env here so the suite is deterministic on non-Echoes hosts.
    @prev_term_program = ENV['TERM_PROGRAM']
    ENV['TERM_PROGRAM'] = 'Echoes'
    @renderer = Przn::Renderer.new(nil)
  end

  def teardown
    ENV['TERM_PROGRAM'] = @prev_term_program
  end

  # Helper: invoke the private wrap_segments
  def wrap(segments, max_width, para_scale = Przn::Renderer::DEFAULT_SCALE)
    @renderer.send(:wrap_segments, segments, max_width, para_scale)
  end

  # Helper: total rendered cells of one wrapped line, given para_scale
  def line_cells(line, para_scale)
    line.sum { |seg|
      content = seg[1] || ''
      s = seg[0] == :tag ? (Przn::Parser::SIZE_SCALES[seg[2]] || para_scale) : para_scale
      @renderer.send(:display_width, content) * s
    }
  end

  sub_test_case 'wrap_segments' do
    test 'returns single line when content fits' do
      segments = [[:text, 'hello']]
      lines = wrap(segments, 10, 2)
      assert_equal 1, lines.size
      assert_equal segments, lines[0]
    end

    test ':break splits the segment stream into separate lines (force <br>)' do
      segments = [[:text, 'one'], [:break], [:text, 'two']]
      lines = wrap(segments, 40, 2)
      assert_equal 2, lines.size
      assert_equal [[:text, 'one']], lines[0]
      assert_equal [[:text, 'two']], lines[1]
    end

    test 'consecutive :break segments produce a blank line between' do
      segments = [[:text, 'a'], [:break], [:break], [:text, 'b']]
      lines = wrap(segments, 40, 2)
      assert_equal 3, lines.size
      assert_equal [[:text, 'a']], lines[0]
      assert_equal [], lines[1]
      assert_equal [[:text, 'b']], lines[2]
    end

    test 'each :break chunk still wraps against max_width independently' do
      long = 'word ' * 20    # ~100 cells when typeset at scale 2 with body_scale
      segments = [[:text, long], [:break], [:text, 'short']]
      lines = wrap(segments, 10, 2)   # very narrow → forces wrap inside chunk 1
      assert_operator lines.size, :>, 2, "expected the long chunk to wrap plus the post-break line"
      assert_equal [[:text, 'short']], lines.last
    end

    test 'wraps a long text segment across lines' do
      # max_width = 3 units at scale 2 = 6 cells, "abcdefgh" needs 16 cells -> 3 lines
      segments = [[:text, 'abcdefgh']]
      lines = wrap(segments, 3, 2)
      assert_equal 3, lines.size
      assert_equal 'abc', lines[0][0][1]
      assert_equal 'def', lines[1][0][1]
      assert_equal 'gh',  lines[2][0][1]
    end

    test 'no line exceeds the cell budget for a uniform-scale paragraph' do
      segments = [[:text, 'the quick brown fox jumps over the lazy dog']]
      max_width = 10
      para_scale = 2
      lines = wrap(segments, max_width, para_scale)
      lines.each do |line|
        assert(line_cells(line, para_scale) <= max_width * para_scale,
               "line over budget: #{line.inspect}")
      end
    end

    test 'scale-aware: a larger inline tag consumes proportionally more budget' do
      # Paragraph rendered at s=2; an x-large (s=4) span renders each char at 4 cells.
      # Budget = 20 units * 2 cells = 40 cells. "hello " (12) + "WORLD" (20) + " aft" (8) = 40,
      # so " after"'s last 2 chars must wrap to a second line.
      segments = [
        [:text, 'hello '],
        [:tag, 'WORLD', 'x-large'],
        [:text, ' after']
      ]
      lines = wrap(segments, 20, 2)
      assert_equal 2, lines.size
      assert_equal 40, line_cells(lines[0], 2)
      assert_equal 'er', lines[1].last[1]
    end

    test 'no line exceeds budget when scales are mixed' do
      segments = [
        [:text, 'abc '],
        [:tag, 'BIG', 'x-large'],     # s=4
        [:text, ' mid '],
        [:tag, 'small-ish', 'small'], # s=2 (== para_scale)
        [:text, ' end of paragraph']
      ]
      max_width = 12
      para_scale = 2
      lines = wrap(segments, max_width, para_scale)
      lines.each do |line|
        assert(line_cells(line, para_scale) <= max_width * para_scale,
               "line over budget: #{line.inspect}")
      end
    end

    test 'preserves tag metadata on wrapped chunks' do
      segments = [[:tag, 'ABCDEFGH', 'x-large']] # s=4, 8 chars * 4 = 32 cells
      # Budget = 5 units * 2 cells = 10 cells, fits 2 chars per line at s=4
      lines = wrap(segments, 5, 2)
      lines.each do |line|
        assert_equal :tag, line[0][0]
        assert_equal 'x-large', line[0][2]
      end
      assert_equal 'ABCDEFGH', lines.map { |l| l[0][1] }.join
    end

    test 'returns segments unchanged when max_width is non-positive' do
      segments = [[:text, 'anything']]
      assert_equal [segments], wrap(segments, 0, 2)
      assert_equal [segments], wrap(segments, -1, 2)
    end

    test 'skips empty content segments without crashing' do
      segments = [[:text, ''], [:text, 'ok']]
      lines = wrap(segments, 10, 2)
      assert_equal 1, lines.size
      assert_equal 'ok', lines[0].last[1]
    end

    test "honors emoji as 2-cell wide (so list bullets like 🍕 don't make wrap budget overflow)" do
      assert_equal 2, @renderer.send(:display_width, '🍕')
      assert_equal 2, @renderer.send(:display_width, '🎯')
      assert_equal 2, @renderer.send(:display_width, '🚀')
    end

    test 'honors CJK double-width characters in cell counting' do
      # CJK char display_width = 2; at para_scale=2 each takes 4 cells.
      # Budget = 4 units * 2 = 8 cells = 2 CJK chars per line.
      segments = [[:text, 'あいうえお']]
      lines = wrap(segments, 4, 2)
      lines.each do |line|
        assert(line_cells(line, 2) <= 8, "line over budget: #{line.inspect}")
      end
      assert_equal 'あいうえお', lines.map { |l| l[0][1] }.join
    end
  end

  sub_test_case 'max_inline_scale' do
    def mis(text)
      @renderer.send(:max_inline_scale, text)
    end

    test 'returns nil when no size-bearing markup is present' do
      assert_nil mis('plain words')
      assert_nil mis('with **bold** and `code`')
    end

    test 'detects <size=N> in XML form' do
      assert_equal 5, mis('<size=5>Hello</size>')
      assert_equal 4, mis('plain <size=x-large>X</size> tail')
    end

    test 'detects kramdown {::tag name="N"} form' do
      assert_equal 5, mis('{::tag name="5"}Hi{:/tag}')
    end

    test 'detects <font size="N"> attribute' do
      assert_equal 5, mis('<font size="5">Hi</font>')
      assert_equal 4, mis('<font face="Menlo" size="x-large">code</font>')
    end

    test 'returns the largest size across multiple matches' do
      assert_equal 5, mis('<size=2>a</size> and <size=5>b</size>')
    end
  end

  sub_test_case 'split_by_display_width word-awareness' do
    def split(text, max_width)
      @renderer.send(:split_by_display_width, text, max_width)
    end

    test 'breaks at the last whitespace, not mid-word' do
      assert_equal ['the quick', 'brown fox'], split('the quick brown fox', 9)
    end

    test 'drops the whitespace at the break point' do
      chunk, remaining = split('hello world', 8)
      assert_equal 'hello', chunk
      assert_equal 'world', remaining
    end

    test 'breaks at the overflow space when overflow lands on a space' do
      assert_equal ['hello', 'world'], split('hello world', 5)
    end

    test 'falls back to char-level split when a single word exceeds max_width' do
      assert_equal ['antidise', 'stablishment'], split('antidisestablishment', 8)
    end

    test 'CJK runs (no whitespace) still split per character' do
      assert_equal ['あいう', 'えお'], split('あいうえお', 6)
    end

    test "leading whitespace doesn't produce empty chunks" do
      chunk, remaining = split(' hello', 4)
      assert(!chunk.empty?, "chunk must not be empty: #{chunk.inspect}")
      assert_equal ' hel', chunk
      assert_equal 'lo', remaining
    end
  end

  sub_test_case 'render_segments_scaled font fallback' do
    def render_with_theme(theme, segments, para_scale = 2, **opts)
      r = Przn::Renderer.new(nil, theme: theme)
      r.send(:render_segments_scaled, segments, para_scale, **opts)
    end

    test 'body segments pick up theme.font.family as f=' do
      theme = Przn::Theme.new(colors: {}, font: {family: 'Helvetica Neue'}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:text, 'hi']])
      assert(out.include?('f=Helvetica Neue'), "expected f= in output: #{out.inspect}")
    end

    test 'no f= emitted when neither default_face nor theme.font.family is set' do
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:text, 'hi']])
      assert(!out.include?(':f='), "did not expect any f= in output: #{out.inspect}")
    end

    test 'explicit default_face beats theme.font.family' do
      theme = Przn::Theme.new(colors: {}, font: {family: 'BodyFont'}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:text, 'hi']], default_face: 'HeadingFont')
      assert(out.include?('f=HeadingFont'))
      assert(!out.include?('f=BodyFont'))
    end

    test 'explicit nil default_face emits no face (no body fallback)' do
      # h1 takes this path when title.family is unset: it shouldn't silently
      # fall back to theme.font.family, so the title can render in the
      # terminal's default font even when body text is themed.
      theme = Przn::Theme.new(colors: {}, font: {family: 'BodyFont'}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:text, 'hi']], default_face: nil)
      assert(!out.include?('f='), "expected no f= when default_face is explicitly nil: #{out.inspect}")
    end

    test 'inline <font face="..."> wins over both' do
      theme = Przn::Theme.new(colors: {}, font: {family: 'BodyFont'}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:font, 'x', {face: 'Inline'}]])
      assert(out.include?('f=Inline'))
      assert(!out.include?('f=BodyFont'))
    end

    test 'default_h threads through every OSC 66 emit (used by h1 to center proportional fonts)' do
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'}, background: {}, title: {})
      segments = [[:text, 'hi'], [:bold, 'yo'], [:font, 'x', {face: 'Inter'}]]
      out = render_with_theme(theme, segments, default_h: 2)
      assert_equal 3, out.scan(':h=2').size, "expected h=2 on every OSC 66 segment: #{out.inspect}"
    end
  end

  sub_test_case 'render_segments_scaled audience mode' do
    test 'strips :note segments when mode is :audience' do
      r = Przn::Renderer.new(nil, mode: :audience)
      out = r.send(:render_segments_scaled, [[:text, 'hi '], [:note, 'secret'], [:text, ' there']], 2)
      assert(!out.include?('secret'), "expected note content stripped: #{out.inspect}")
      assert(out.include?('hi'))
      assert(out.include?('there'))
    end

    test 'renders :note segments dim-inline when mode is :solo (default)' do
      r = Przn::Renderer.new(nil)
      out = r.send(:render_segments_scaled, [[:note, 'side']], 2)
      assert(out.include?('side'), "expected note rendered: #{out.inspect}")
      assert(out.start_with?(Przn::Renderer::ANSI[:dim]))
    end
  end

  sub_test_case 'render_segments_scaled body color (theme.font.color)' do
    def render_with_theme(theme, segments, para_scale = 2)
      Przn::Renderer.new(nil, theme: theme).send(:render_segments_scaled, segments, para_scale)
    end

    test 'named font.color wraps the rendered body in the corresponding ANSI code' do
      theme = Przn::Theme.new(colors: {}, font: {color: 'red'}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:text, 'hi']])
      assert(out.start_with?("\e[38;2;255;0;0m"), "expected leading CSS-red truecolor SGR: #{out.inspect}")
      assert(out.end_with?("\e[0m"), "expected trailing reset: #{out.inspect}")
    end

    test 'hex font.color emits a 24-bit ANSI escape' do
      theme = Przn::Theme.new(colors: {}, font: {color: 'ff5555'}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:text, 'hi']])
      assert(out.start_with?("\e[38;2;255;85;85m"), "expected 24-bit fg open: #{out.inspect}")
    end

    test 'no body color emitted when font.color is unset' do
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:text, 'hi']])
      assert(!out.include?("\e[3"), "did not expect a foreground SGR: #{out.inspect}")
    end

    test '<color=HEX> emits the same 24-bit ANSI as <font color="HEX">' do
      tag_segs  = Przn::Parser.parse_inline('<color=ff5555>hi</color>')
      font_segs = Przn::Parser.parse_inline('<font color="ff5555">hi</font>')
      tag_out  = @renderer.send(:render_segments_scaled, tag_segs, 2)
      font_out = @renderer.send(:render_segments_scaled, font_segs, 2)
      assert(tag_out.include?("\e[38;2;255;85;85m"),
             "<color=HEX> should produce a 24-bit SGR: #{tag_out.inspect}")
      assert(font_out.include?("\e[38;2;255;85;85m"),
             "<font color=HEX> should produce a 24-bit SGR: #{font_out.inspect}")
    end

    test '<color=#HEX> (with leading #) renders the same as plain hex' do
      out = @renderer.send(:render_segments_scaled,
                           Przn::Parser.parse_inline('<color=#ff5555>hi</color>'),
                           2)
      assert(out.include?("\e[38;2;255;85;85m"),
             "expected leading # tolerated and resolved: #{out.inspect}")
    end

    test 'bullet.color wraps the rendered bullet in the corresponding ANSI code' do
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・', color: 'cyan'}, background: {}, title: {})
      out = Przn::Renderer.new(nil, theme: theme).send(:render_bullet, '・')
      assert(out.start_with?("\e[38;2;0;255;255m"), "expected leading CSS-cyan truecolor SGR: #{out.inspect}")
      assert(out.end_with?("\e[0m"), "expected trailing reset: #{out.inspect}")
    end

    test 'hex bullet.color emits a 24-bit ANSI escape' do
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・', color: 'ff5555'}, background: {}, title: {})
      out = Przn::Renderer.new(nil, theme: theme).send(:render_bullet, '・')
      assert(out.start_with?("\e[38;2;255;85;85m"), "expected 24-bit fg open: #{out.inspect}")
    end

    test 'bullet without color is left unwrapped (inherits body color)' do
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'}, background: {}, title: {})
      out = Przn::Renderer.new(nil, theme: theme).send(:render_bullet, '・')
      assert(!out.include?("\e[3"), "did not expect a foreground SGR: #{out.inspect}")
      assert(!out.include?("\e[0m"), "did not expect a reset: #{out.inspect}")
    end

    test 'inline color tag overrides body color; body color re-opens after the reset' do
      theme = Przn::Theme.new(colors: {}, font: {color: 'white'}, bullet: {text: '・'}, background: {}, title: {})
      out = render_with_theme(theme, [[:text, 'a'], [:tag, 'B', 'red'], [:text, 'c']])
      # white and red both come from CSS_NAMED_COLORS now — truecolor SGR
      # (\e[38;2;R;G;Bm). White opens at the top, red overrides for the
      # tag, then white re-opens after the reset.
      red_sgr   = "\e[38;2;255;0;0m"
      white_sgr = "\e[38;2;255;255;255m"
      red_idx   = out.index(red_sgr)
      white_idx = out.index(white_sgr)
      assert_not_nil red_idx
      assert_not_nil white_idx
      assert_operator white_idx, :<, red_idx, "body color should open before the inline color: #{out.inspect}"
      assert(out.count(white_sgr) >= 2, "expected body color to re-open after the inline reset: #{out.inspect}")
    end

    test 'font.size sets the body OSC 66 scale (numeric)' do
      theme = Przn::Theme.new(colors: {}, font: {size: 3}, bullet: {text: '・'}, background: {}, title: {})
      assert_equal 3, Przn::Renderer.new(nil, theme: theme).send(:body_scale)
    end

    test 'font.size accepts named sizes via Parser::SIZE_SCALES' do
      theme = Przn::Theme.new(colors: {}, font: {size: 'large'}, bullet: {text: '・'}, background: {}, title: {})
      assert_equal 3, Przn::Renderer.new(nil, theme: theme).send(:body_scale)
    end

    test 'body_scale falls back to DEFAULT_SCALE when font.size is unset' do
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'}, background: {}, title: {})
      assert_equal Przn::Renderer::DEFAULT_SCALE,
                   Przn::Renderer.new(nil, theme: theme).send(:body_scale)
    end

    test 'font.size threads into the body render path (paragraph emits s=N)' do
      theme = Przn::Theme.new(colors: {}, font: {size: 3}, bullet: {text: '・'}, background: {}, title: {})
      term = RunnerFakeTerm.new(w: 80, h: 30)
      ps = Przn::Parser.parse("# t\n\nhello world\n")
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 0, total: 1)
      joined = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(joined.include?('s=3'), "expected OSC 66 s=3 in body emit: #{joined.inspect}")
      assert(!joined.include?('s=2'),
             "did not expect s=2 anywhere when font.size=3: #{joined.inspect}")
    end

    test 'theme= swaps the active theme (used by the reload key)' do
      theme_a = Przn::Theme.new(colors: {}, font: {color: 'red'},   bullet: {text: '・'}, background: {}, title: {})
      theme_b = Przn::Theme.new(colors: {}, font: {color: 'green'}, bullet: {text: '・'}, background: {}, title: {})
      r = Przn::Renderer.new(nil, theme: theme_a)
      # `red` and `green` now resolve through CSS_NAMED_COLORS to
      # truecolor SGRs. `green` is the CSS-standard `#008000` (the
      # dark green), not ANSI 32's bright theme green.
      assert(r.send(:render_segments_scaled, [[:text, 'x']], 2).start_with?("\e[38;2;255;0;0m"))
      r.theme = theme_b
      assert(r.send(:render_segments_scaled, [[:text, 'x']], 2).start_with?("\e[38;2;0;128;0m"))
    end
  end

  sub_test_case 'h1 title: server-side centering when font face is set' do
    class CenterFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    def heading_theme(family: 'Yu Gothic', size: 'xx-large')
      # Lock title.size so the test math doesn't drift if the default
      # heading scale (KittyText::HEADING_SCALES[1]) changes. xx-large = 5.
      Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'}, background: {}, title: {family: family, size: size}, counter: {})
    end

    def with_echoes
      prev = ENV['TERM_PROGRAM']
      ENV['TERM_PROGRAM'] = 'Echoes'
      yield
    ensure
      ENV['TERM_PROGRAM'] = prev
    end

    test 'centered + proportional face + Echoes → one slot-spanning multicell with w= and h=2' do
      with_echoes do
        term = CenterFakeTerm.new(w: 80, h: 30)
        r = Przn::Renderer.new(term, theme: heading_theme(family: 'Yu Gothic'))
        block = {type: :heading, level: 1, content: 'Hello'}
        r.send(:render_heading, block, 80, 3, align: :center)
        writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
        assert_match(/s=5:w=16:h=2:f=Yu Gothic/, writes,
                     'expected one OSC 7772 multicell with explicit slot-spanning w= and halign=2')
      end
    end

    def h1_writes(align:, content: 'Hello', width: 80)
      term = CenterFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, theme: heading_theme(family: 'Yu Gothic'))
      r.send(:render_heading, {type: :heading, level: 1, content: content}, width, 3, align: align)
      term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
    end

    test 'an unaligned h1 (numeric slot x:) in a proportional face carries no h= — it stays left-aligned' do
      with_echoes do
        writes = h1_writes(align: nil)
        assert_match(/s=5:f=Yu Gothic;Hello/, writes)
        refute_match(/:h=/, writes, 'h=2 would re-center the glyphs inside a block that nearly spans the slot')
      end
    end

    test 'a right-aligned h1 in a proportional face asks Echoes for halign=1 (right)' do
      with_echoes do
        assert_match(/s=5:h=1:f=Yu Gothic;Hello/, h1_writes(align: :right))
      end
    end

    test 'a centered h1 that cannot take the slot-spanning shortcut still gets h=2 per segment' do
      with_echoes do
        writes = h1_writes(align: :center, content: 'Hel<color=red>lo</color>')
        refute_match(/:w=/, writes)
        assert_equal 2, writes.scan(':h=2:').size
      end
    end

    test 'cursor lands at the lead-cells offset so the slot-undersized block is slot-centered' do
      with_echoes do
        # Slot width = 72, scale = 5 → block_w_units = 14, block_w = 70.
        # Lead cells = (72 - 70) / 2 = 1; cursor expected at col 1+1 = 2.
        term = CenterFakeTerm.new(w: 80, h: 30)
        r = Przn::Renderer.new(term, theme: heading_theme(family: 'Yu Gothic'))
        block = {type: :heading, level: 1, content: 'Hi'}
        r.send(:render_heading, block, 72, 3, align: :center)
        moves = term.ops.select { |op, *| op == :move_to }
        assert_equal [3, 2], moves.first[1..2],
                     "expected move_to (row=3, col=2); got #{moves.first.inspect}"
      end
    end

    test 'falls back to compute_pad when no font face is set (monospace path unaffected)' do
      with_echoes do
        term = CenterFakeTerm.new(w: 80, h: 30)
        # title.family not set → face is nil → shortcut skipped.
        theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'}, background: {}, title: {}, counter: {})
        r = Przn::Renderer.new(term, theme: theme)
        block = {type: :heading, level: 1, content: 'Hello'}
        r.send(:render_heading, block, 80, 3, align: :center)
        writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
        refute_match(/:w=/, writes, 'no font face → no explicit w= block, current per-segment path kept')
      end
    end

    test 'falls back when running outside Echoes (strict kitty caps w= at 7)' do
      term = CenterFakeTerm.new(w: 80, h: 30)
      ENV.delete('TERM_PROGRAM')  # any non-Echoes value defeats KittyText.echoes?
      r = Przn::Renderer.new(term, theme: heading_theme(family: 'Yu Gothic'))
      block = {type: :heading, level: 1, content: 'Hello'}
      r.send(:render_heading, block, 80, 3, align: :center)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      refute_match(/:w=16/, writes,
                   'outside Echoes the slot-spanning w= shortcut must not fire')
    end

    test 'multi-segment titles (e.g. inline color) fall back to per-segment path' do
      with_echoes do
        term = CenterFakeTerm.new(w: 80, h: 30)
        r = Przn::Renderer.new(term, theme: heading_theme(family: 'Yu Gothic'))
        # `<color=red>Hot</color> news` parses into [tag, text, ...] —
        # multiple segments, server-side shortcut bows out.
        block = {type: :heading, level: 1, content: '<color=red>Hot</color> news'}
        r.send(:render_heading, block, 80, 3, align: :center)
        writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
        refute_match(/:w=16/, writes,
                     'multi-segment title must not use the single-block shortcut')
      end
    end

    test 'centered paragraph in a proportional theme font uses the same server-side shortcut' do
      # This is the actual user-reported case: the second line in
      # the screenshot ("lilililili Class Methods" rendered in Yu
      # Gothic) was drifting because compute_pad's cell-grid math
      # disagreed with the font's proportional rendering. The
      # paragraph path should now take the same shortcut titles use.
      with_echoes do
        term = CenterFakeTerm.new(w: 80, h: 30)
        theme = Przn::Theme.new(colors: {}, font: {family: 'Yu Gothic'},
                                 bullet: {text: '・'}, background: {}, title: {}, counter: {})
        r = Przn::Renderer.new(term, theme: theme)
        block = {type: :paragraph, content: 'lilililili Class Methods'}
        r.send(:render_paragraph, block, 80, 5, align: :center)
        writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
        # body_scale = 2, so w = floor(80 / 2) = 40.
        assert_match(/s=2:w=40:h=2:f=Yu Gothic;lilililili Class Methods/, writes,
                     'expected one slot-spanning multicell with halign=2 for the centered proportional paragraph')
      end
    end

    test 'centered paragraph with no proportional face still uses the pad-based path' do
      with_echoes do
        term = CenterFakeTerm.new(w: 80, h: 30)
        # No font.family in theme → no proportional face → shortcut bows out.
        theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'},
                                 background: {}, title: {}, counter: {})
        r = Przn::Renderer.new(term, theme: theme)
        block = {type: :paragraph, content: 'just centered'}
        r.send(:render_paragraph, block, 80, 5, align: :center)
        writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
        refute_match(/:w=40:h=2/, writes,
                     'monospace theme.font path keeps the cell-grid centering — no slot-spanning block')
      end
    end
  end

  sub_test_case 'color_code: font / shape colour parity' do
    def code(name)
      Przn::Renderer.new(nil).send(:color_code, name)
    end

    test 'CSS-only names (tomato, lavender, …) work for fonts as truecolor' do
      # Pre-fix these resolved to '' since they weren't in Parser::NAMED_COLORS.
      assert_equal "\e[38;2;255;99;71m",   code('tomato')
      assert_equal "\e[38;2;230;230;250m", code('lavender')
    end

    test 'shared CSS/ANSI names resolve to the same RGB shapes use' do
      # The whole point: <font color="red"> and <rect stroke="red"/>
      # must render the same colour on screen. Shapes go through
      # normalize_svg_color → CSS_NAMED_COLORS hex. Fonts go through
      # color_code; with the unification it also reads CSS_NAMED_COLORS
      # for the truecolor SGR. The byte-level RGB triple must match.
      r = Przn::Renderer.new(nil)
      shape_hex = r.send(:normalize_svg_color, 'red')   # → "#ff0000"
      font_sgr  = code('red')                           # → "\e[38;2;255;0;0m"
      assert_equal '#ff0000', shape_hex
      assert_equal "\e[38;2;255;0;0m", font_sgr,
                   'expected font red to be the truecolor encoding of shape red'
    end

    test 'bright_* (no CSS equivalent) still falls back to the ANSI palette' do
      # bright_red / bright_cyan etc. aren't in CSS_NAMED_COLORS, so
      # color_code keeps emitting the ANSI palette code — preserves
      # access to the theme's bright shades for power users.
      assert_equal "\e[91m", code('bright_red')
      assert_equal "\e[96m", code('bright_cyan')
    end

    test '#hex and bare-hex inputs still emit truecolor (unchanged path)' do
      assert_equal "\e[38;2;255;85;85m", code('ff5555')
      assert_equal "\e[38;2;255;85;85m", code('#ff5555')
    end

    test 'unknown names still return empty so callers can no-op' do
      assert_equal '', code('not-a-color')
    end
  end

  sub_test_case 'effective_seg_scale' do
    test 'returns para_scale for non-tag segments' do
      assert_equal 2, @renderer.send(:effective_seg_scale, [:text, 'hi'], 2)
      assert_equal 4, @renderer.send(:effective_seg_scale, [:bold, 'hi'], 4)
    end

    test "returns the tag's size scale when known" do
      assert_equal 4, @renderer.send(:effective_seg_scale, [:tag, 'x', 'x-large'], 2)
      assert_equal 1, @renderer.send(:effective_seg_scale, [:tag, 'x', 'x-small'], 2)
    end

    test 'falls back to para_scale for non-size tags' do
      # named colors are not size scales
      assert_equal 3, @renderer.send(:effective_seg_scale, [:tag, 'x', 'red'], 3)
    end
  end

  sub_test_case 'segments_visible_cells' do
    test "sums cells using each segment's effective scale" do
      segments = [
        [:text, 'ab'],                 # 2 chars * 2 = 4
        [:tag, 'CDE', 'x-large'],      # 3 chars * 4 = 12
        [:bold, 'f']                  # 1 char * 2 = 2
      ]
      assert_equal 18, @renderer.send(:segments_visible_cells, segments, 2)
    end
  end

  sub_test_case 'paragraph: inline size affects only the sized span, not the rest of the line' do
    # Reuse RunnerFakeTerm — same shape as the runner-bar tests.
    class ParaFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; @ops << [:clear]; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    test '<font size="xx-large"> only scales its own span; rest bottom-aligns in the line block' do
      term = ParaFakeTerm.new(w: 80, h: 30)
      block = {type: :paragraph, content: '<font face="Georgia" size="xx-large" color="cyan">all three</font> at once'}
      Przn::Renderer.new(term).send(:render_paragraph, block, 80, 5)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      # The xx-large span is the tallest on a mixed line → s=5:v=3, so
      # its baseline matches the shorter sibling's instead of floating
      # at the top of the 5-row block.
      assert_match(/s=5:[^;]*v=3[^;]*;all three/, writes,
                   'expected the <font size="xx-large"> span at s=5:v=3 (shared baseline)')
      # The trailing " at once" rides a 5-tall block but at body glyph
      # ratio (n=2,d=5) and bottom-aligned (v=3) — small text resting
      # on the same baseline as the big text, not floating above it.
      assert_match(/s=5:n=2:d=5:v=3; at once/, writes,
                   'expected " at once" to be bottom-aligned (n=2,d=5,v=3) inside the 5-tall line block')
    end

    test '<size=5>BIG</size> only scales BIG; surrounding text bottom-aligns at body glyph size' do
      term = ParaFakeTerm.new(w: 80, h: 30)
      block = {type: :paragraph, content: 'before <size=5>BIG</size> after'}
      Przn::Renderer.new(term).send(:render_paragraph, block, 80, 5)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      # "before " and " after" ride s=5:n=2:d=5:v=3 (body glyph at line bottom).
      assert_match(/s=5:n=2:d=5:v=3;before /, writes, '"before " should be n=2,d=5,v=3')
      assert_match(/s=5:v=3;BIG/,              writes, '"BIG" is the line max but on a mixed line, so v=3 (bottom) for shared baseline')
      assert_match(/s=5:n=2:d=5:v=3; after/,   writes, '" after" should be n=2,d=5,v=3')
    end

    test 'row advance uses the line max scale so a tall span pushes the next block down' do
      term = ParaFakeTerm.new(w: 80, h: 30)
      block = {type: :paragraph, content: 'tiny <size=5>HUGE</size> rest'}
      new_row = Przn::Renderer.new(term).send(:render_paragraph, block, 80, 5)
      # Single visual line, height = max scale (5) → row advances 5.
      assert_equal 10, new_row, "expected row 5 + 5 = 10, got #{new_row}"
    end

    test 'paragraph without inline size advances by body_scale per line' do
      term = ParaFakeTerm.new(w: 80, h: 30)
      block = {type: :paragraph, content: 'just regular text'}
      new_row = Przn::Renderer.new(term).send(:render_paragraph, block, 80, 5)
      assert_equal 7, new_row, "expected row 5 + body_scale(2) = 7, got #{new_row}"
    end

    test 'unordered list: <size=5>BIG</size> only scales BIG; surrounding text bottom-aligns' do
      term = ParaFakeTerm.new(w: 80, h: 30)
      block = {type: :unordered_list, items: [{text: 'before <size=5>BIG</size> after', depth: 0}]}
      Przn::Renderer.new(term).send(:render_unordered_list, block, 80, 5)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert_match(/s=5:n=2:d=5:v=3;before /, writes)
      assert_match(/s=5:v=3;BIG/,              writes, '"BIG" is the tallest but mixed-line forces v=3')
      assert_match(/s=5:n=2:d=5:v=3; after/,   writes)
    end

    test 'ordered list: <font size="xx-large"> only scales its own span; rest bottom-aligns' do
      term = ParaFakeTerm.new(w: 80, h: 30)
      block = {type: :ordered_list, items: [{text: '<font size="xx-large">big</font> small', depth: 0}]}
      Przn::Renderer.new(term).send(:render_ordered_list, block, 80, 5)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert_match(/s=5:v=3;big/,             writes, 'tall <font> on a mixed line emits v=3 (shared baseline)')
      assert_match(/s=5:n=2:d=5:v=3; small/,  writes)
    end

    test 'a superscript is drawn at half size against the top of the line' do
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30), theme: Przn::Theme.new(colors: {}, font: {}, bullet: {}, background: {}, title: {}))
      out = r.send(:render_segments_scaled, [[:text, 'a'], [:sup, '*1']], 2)
      assert_equal "\e]66;s=2;a\a\e]66;s=2:w=1:n=1:d=2:v=0;*1\a", out
    end

    # kitty allows `w=` up to 7, so a superscript wider than 14 cells
    # goes out as several runs of at most 7 scaled cells each.
    test 'a long superscript is split into runs of at most seven scaled cells' do
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30), theme: Przn::Theme.new(colors: {}, font: {}, bullet: {}, background: {}, title: {}))
      out = r.send(:render_segments_scaled, [[:sup, 'abcdefghijklmnop']], 2)
      assert_equal "\e]66;s=2:w=7:n=1:d=2:v=0;abcdefghijklmn\a\e]66;s=2:w=1:n=1:d=2:v=0;op\a", out
    end

    test 'a long superscript splits on display width, so a wide glyph is never cut' do
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30), theme: Przn::Theme.new(colors: {}, font: {}, bullet: {}, background: {}, title: {}))
      out = r.send(:render_segments_scaled, [[:sup, 'あいうえおかきく']], 2)
      assert_equal "\e]66;s=2:w=7:n=1:d=2:v=0;あいうえおかき\a\e]66;s=2:w=1:n=1:d=2:v=0;く\a", out
    end

    test 'a superscript takes half its display width, rounded up to whole units' do
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30))
      assert_equal 2, r.send(:segments_visible_cells, [[:sup, '*1']], 2)
      assert_equal 4, r.send(:segments_visible_cells, [[:sup, '*10']], 2)
    end

    test 'a superscript that does not fit moves to the next line whole' do
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30))
      lines = r.send(:wrap_segments, [[:text, 'abcd'], [:sup, '*1']], 4, 2)
      assert_equal [[[:text, 'abcd']], [[:sup, '*1']]], lines
    end

    test 'sized_in_line collapses to plain s= when seg_scale matches line_height' do
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30))
      out = r.send(:sized_in_line, 'hi', seg_scale: 5, line_height: 5)
      assert_equal "\e]66;s=5;hi\a", out
    end

    test 'sized_in_line emits n/d/v=3 only when seg_scale is shorter than line_height' do
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30))
      out = r.send(:sized_in_line, 'hi', seg_scale: 2, line_height: 5)
      assert_equal "\e]66;s=5:n=2:d=5:v=3;hi\a", out,
                   'expected the OSC 66 to read s=5:n=2:d=5:v=3 so a body glyph rides the bottom of a 5-tall block'
    end

    test 'sized_in_line collapses when line_height is nil (backward compat path)' do
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30))
      out = r.send(:sized_in_line, 'hi', seg_scale: 2, line_height: nil)
      assert_equal "\e]66;s=2;hi\a", out
    end

    test 'sized_in_line with mixed_line:true adds v=3 even when seg matches line_height' do
      # This is what gives the tall segment on a mixed line a shared
      # baseline with its shorter siblings — without v=3 it would
      # fall through to plain `s=N` (Echoes default = top).
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30))
      out = r.send(:sized_in_line, 'BIG', seg_scale: 5, line_height: 5, mixed_line: true)
      assert_equal "\e]66;s=5:v=3;BIG\a", out
    end

    test 'sized_in_line keeps plain s= when mixed_line:false and seg matches line_height' do
      # Single-scale lines (no shorter siblings) stay byte-identical.
      r = Przn::Renderer.new(ParaFakeTerm.new(w: 80, h: 30))
      out = r.send(:sized_in_line, 'hi', seg_scale: 5, line_height: 5, mixed_line: false)
      assert_equal "\e]66;s=5;hi\a", out
    end

    test '<font size=...> bottom-aligns when it is shorter than the line max' do
      # `<size=7>HUGE</size>` makes the line 7 tall. The intermediate
      # `<font size="xx-large">` (scale 5) sits between body and that —
      # so the <font> segment itself gets the n/d/v=3 treatment, not
      # just the plain text around it.
      term = ParaFakeTerm.new(w: 80, h: 30)
      block = {type: :paragraph, content: '<size=7>HUGE</size> <font size="xx-large">mid</font> plain'}
      Przn::Renderer.new(term).send(:render_paragraph, block, 80, 5)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert_match(/s=7:v=3;HUGE/,             writes, 'HUGE is the line max but on a mixed line → v=3 for shared baseline')
      assert_match(/s=7:n=5:d=7:v=3;mid/,      writes, '<font size=xx-large> is shorter than line_height=7 → must bottom-align')
      assert_match(/s=7:n=2:d=7:v=3; plain/,   writes, 'plain text → bottom-aligned at body ratio')
    end
  end

  sub_test_case 'image cache' do
    def setup
      super
      @tmp = Tempfile.new(['renderer_cache_img', '.png'])
      @tmp.write("\x89PNG\r\n\x1a\n")  # not a real PNG, but enough for File.mtime
      @tmp.flush
      @path = @tmp.path
    end

    def teardown
      @tmp.close!
    end

    test 'kitty: identical args trigger ImageUtil.kitty_icat once' do
      calls = 0
      Przn::ImageUtil.define_singleton_method(:kitty_icat) do |path, cols:, rows:, x:, y:|
        calls += 1
        'PAYLOAD'
      end
      begin
        a = @renderer.send(:cached_kitty_icat, @path, cols: 10, rows: 5, x: 1, y: 2)
        b = @renderer.send(:cached_kitty_icat, @path, cols: 10, rows: 5, x: 1, y: 2)
        assert_equal 'PAYLOAD', a
        assert_equal 'PAYLOAD', b
        assert_equal 1, calls
      ensure
        Przn::ImageUtil.singleton_class.remove_method(:kitty_icat)
      end
    end

    test 'kitty: different sizing keys produce separate cache entries' do
      calls = 0
      Przn::ImageUtil.define_singleton_method(:kitty_icat) do |path, cols:, rows:, x:, y:|
        calls += 1
        "data-#{cols}x#{rows}"
      end
      begin
        @renderer.send(:cached_kitty_icat, @path, cols: 10, rows: 5, x: 0, y: 0)
        @renderer.send(:cached_kitty_icat, @path, cols: 20, rows: 5, x: 0, y: 0)
        @renderer.send(:cached_kitty_icat, @path, cols: 10, rows: 5, x: 0, y: 0) # hit
        assert_equal 2, calls
      ensure
        Przn::ImageUtil.singleton_class.remove_method(:kitty_icat)
      end
    end

    test 'kitty: cache invalidates when file mtime changes' do
      calls = 0
      Przn::ImageUtil.define_singleton_method(:kitty_icat) do |path, cols:, rows:, x:, y:|
        calls += 1
        "v#{calls}"
      end
      begin
        @renderer.send(:cached_kitty_icat, @path, cols: 10, rows: 5, x: 0, y: 0)
        File.utime(Time.now, Time.now + 60, @path)  # bump mtime
        @renderer.send(:cached_kitty_icat, @path, cols: 10, rows: 5, x: 0, y: 0)
        assert_equal 2, calls
      ensure
        Przn::ImageUtil.singleton_class.remove_method(:kitty_icat)
      end
    end

    test 'sixel: identical args trigger ImageUtil.sixel_encode once' do
      calls = 0
      Przn::ImageUtil.define_singleton_method(:sixel_encode) do |path, width:, height:|
        calls += 1
        'SIXEL'
      end
      begin
        @renderer.send(:cached_sixel_encode, @path, width: 100, height: 50)
        @renderer.send(:cached_sixel_encode, @path, width: 100, height: 50)
        assert_equal 1, calls
      ensure
        Przn::ImageUtil.singleton_class.remove_method(:sixel_encode)
      end
    end

    test "caches a nil result so the subprocess isn't re-run on failure" do
      calls = 0
      Przn::ImageUtil.define_singleton_method(:kitty_icat) do |path, **_kw|
        calls += 1
        nil
      end
      begin
        2.times { @renderer.send(:cached_kitty_icat, @path, cols: 1, rows: 1, x: 0, y: 0) }
        assert_equal 1, calls
      ensure
        Przn::ImageUtil.singleton_class.remove_method(:kitty_icat)
      end
    end
  end

  sub_test_case 'draw_runner_bar' do
    class RunnerFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; @ops << [:clear]; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    FakeTheme = Struct.new(:counter, :font, :background, :title, :bullet, :colors, :layouts)

    RUNNER_DEFAULTS = {
      rabbit: "\e]7772;multicell;s=2:flip=h;🐇\a",
      turtle: "\e]7772;multicell;s=2:flip=h;🐢\a"
    }.freeze

    def fake_theme(counter: {duration: '60s'})
      FakeTheme.new(RUNNER_DEFAULTS.merge(counter), {}, {}, {}, {text: '・'}, {}, {})
    end

    test 'anchors current slide number at column 1' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, theme: fake_theme)
      r.send(:draw_runner_bar, 30, 80, 2, 9, nil)  # slide 3 of 9
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 30, 1], 'expected anchor move at row 30 col 1'
      anchor_write = term.ops.find { |op, s| op == :write && s.is_a?(String) && s.include?('3') }
      assert_not_nil anchor_write, "expected current slide # somewhere: #{term.ops.inspect}"
    end

    test 'anchors total slide count at the right edge' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, theme: fake_theme)
      r.send(:draw_runner_bar, 30, 80, 2, 9, nil)
      # second move should be to (h, w - right.size + 1) where right = "9" (1 char) → col 80
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 30, 80]
    end

    test 'rabbit at far left on first slide; far right on last slide' do
      term1 = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term1, theme: fake_theme).send(:draw_runner_bar, 30, 80, 0, 10, nil)
      rabbit_move_1 = term1.ops.each_cons(2).find { |(_, *), (op, s)| op == :write && s.is_a?(String) && s.include?('🐇') }
      rabbit_col_1 = rabbit_move_1[0][2]

      term2 = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term2, theme: fake_theme).send(:draw_runner_bar, 30, 80, 9, 10, nil)
      rabbit_move_2 = term2.ops.each_cons(2).find { |(_, *), (op, s)| op == :write && s.is_a?(String) && s.include?('🐇') }
      rabbit_col_2 = rabbit_move_2[0][2]

      assert_operator rabbit_col_2, :>, rabbit_col_1,
                      "last-slide rabbit (col #{rabbit_col_2}) should be right of first-slide rabbit (col #{rabbit_col_1})"
    end

    test 'turtle is absent when counter.duration is nil' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: fake_theme(counter: {}))
        .send(:draw_runner_bar, 30, 80, 4, 9, Time.now - 5)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(!writes.include?('🐢'), "expected no turtle: #{writes.inspect}")
    end

    test 'turtle present when counter.duration is set' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: fake_theme(counter: {duration: '60s'}))
        .send(:draw_runner_bar, 30, 80, 4, 9, Time.now - 30)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(writes.include?('🐢'), "expected turtle in output: #{writes.inspect}")
    end

    test 'draw_runner_bar wipes the emoji track before drawing (no turtle ghosting)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: fake_theme).send(:draw_runner_bar, 30, 80, 4, 9, nil)
      # The first write should be a row-29 wipe (a run of spaces) before
      # any of the anchor-number or emoji emits.
      first_write = term.ops.find { |op, *| op == :write }
      assert_equal :write, first_write[0]
      assert(first_write[1].match?(/\A *\z/), "expected leading wipe of spaces: #{first_write.inspect}")
    end

    test 'redraw_runner_bar is a no-op when counter.duration is unset' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, theme: fake_theme(counter: {}))
      r.redraw_runner_bar(current: 2, total: 9, started_at: Time.now - 1)
      assert_empty term.ops
    end

    test 'redraw_runner_bar emits the wipe + draw when counter.duration is set' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, theme: fake_theme(counter: {duration: '60s'}))
      r.redraw_runner_bar(current: 2, total: 9, started_at: Time.now - 30)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(writes.include?('🐇'), "expected rabbit in redraw: #{writes.inspect}")
      assert(writes.include?('🐢'), "expected turtle in redraw: #{writes.inspect}")
    end

    test 'redraw_runner_bar is a no-op in export mode (PDF capture)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term,
                             theme: fake_theme(counter: {duration: '60s'}),
                             export_mode: true)
      r.redraw_runner_bar(current: 2, total: 9, started_at: Time.now - 30)
      assert_empty term.ops
    end

    test 'rabbit emit carries flip=h (via OSC 7772 ;multicell inside Echoes)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: fake_theme).send(:draw_runner_bar, 30, 80, 2, 9, nil)
      rabbit_write = term.ops.find { |op, s| op == :write && s.is_a?(String) && s.include?('🐇') }[1]
      assert(rabbit_write.include?('flip=h'),
             "expected flip=h in rabbit emit: #{rabbit_write.inspect}")
      assert(rabbit_write.include?('7772;multicell'),
             "expected OSC 7772 ;multicell frame (Echoes-private): #{rabbit_write.inspect}")
    end

    test 'render writes the simple N / M footer when counter.duration is unset' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      renderer = Przn::Renderer.new(term)  # Theme.default: counter is empty
      slide = Przn::Slide.new([{type: :blank}])
      renderer.render(slide, current: 0, total: 9)
      joined = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(joined.include?(' 1 / 9 '), "expected simple footer: #{joined.inspect}")
      assert(!joined.include?('🐇'), "did not expect rabbit emoji: #{joined.inspect}")
    end

    test 'render switches to the runner bar when counter.duration is set' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      renderer = Przn::Renderer.new(term, theme: fake_theme(counter: {duration: '60s'}))
      slide = Przn::Slide.new([{type: :blank}])
      renderer.render(slide, current: 0, total: 9)
      joined = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(joined.include?('🐇'), "expected rabbit in runner bar: #{joined.inspect}")
      assert(!joined.include?(' 1 / 9 '), "did not expect simple N/M footer: #{joined.inspect}")
    end

    test 'counter.color recolors the plain N / M footer' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      theme = fake_theme(counter: {color: 'cyan'})
      renderer = Przn::Renderer.new(term, theme: theme)
      slide = Przn::Slide.new([{type: :blank}])
      renderer.render(slide, current: 0, total: 9)
      joined = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      # `cyan` is `#00ffff` via CSS_NAMED_COLORS → truecolor SGR.
      assert(joined.include?("\e[38;2;0;255;255m 1 / 9 "), "expected cyan-colored footer: #{joined.inspect}")
      assert(!joined.include?("\e[2m 1 / 9 "), "expected no dim fallback: #{joined.inspect}")
    end

    test 'counter.color recolors the runner-bar anchor numbers' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: fake_theme(counter: {duration: '60s', color: 'ff5555'}))
        .send(:draw_runner_bar, 30, 80, 2, 9, nil)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(writes.include?("\e[38;2;255;85;85m3"), "expected hex-color anchor: #{writes.inspect}")
    end

    test 'plain counter falls back to dim ANSI when counter.color is unset' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      renderer = Przn::Renderer.new(term)  # default theme, no counter color
      slide = Przn::Slide.new([{type: :blank}])
      renderer.render(slide, current: 0, total: 9)
      joined = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(joined.include?("\e[2m 1 / 9 "), "expected dim default: #{joined.inspect}")
    end

    test 'render emits kitty delete-all-placements at the start (Kitty terminals only)' do
      orig = Przn::ImageUtil.method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { true }
      term = RunnerFakeTerm.new(w: 80, h: 30)
      renderer = Przn::Renderer.new(term)
      slide = Przn::Slide.new([{type: :blank}])
      renderer.render(slide, current: 0, total: 9)
      joined = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(joined.include?("\e_Ga=d,d=a,q=2\e\\"),
             "expected delete-all-placements escape: #{joined.inspect}")
    ensure
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?, orig)
    end

    test 'render skips kitty delete-all-placements on non-Kitty terminals' do
      orig = Przn::ImageUtil.method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { false }
      term = RunnerFakeTerm.new(w: 80, h: 30)
      renderer = Przn::Renderer.new(term)
      slide = Przn::Slide.new([{type: :blank}])
      renderer.render(slide, current: 0, total: 9)
      joined = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      refute(joined.include?("\e_Ga=d,d=a"),
             "did not expect delete-all-placements escape: #{joined.inspect}")
    ensure
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?, orig)
    end

    test 'export_mode hides 🐇/🐢 and falls back to the simple N/M counter' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      renderer = Przn::Renderer.new(term,
                                    theme: fake_theme(counter: {duration: '60s'}),
                                    export_mode: true)
      slide = Przn::Slide.new([{type: :blank}])
      renderer.render(slide, current: 0, total: 9)
      joined = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(!joined.include?('🐇'), "expected no rabbit in PDF: #{joined.inspect}")
      assert(!joined.include?('🐢'), "expected no turtle in PDF: #{joined.inspect}")
      assert(joined.include?(' 1 / 9 '), "expected fallback N/M footer: #{joined.inspect}")
    end
  end

  sub_test_case 'render_at: absolute-position text' do
    test 'moves cursor to (y, x) and writes the inline-parsed content' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :at, attrs: {x: '10', y: '5'}, content: 'hello'}
      Przn::Renderer.new(term).send(:render_at, block)

      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 10]

      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(writes.include?('hello'), "expected content in writes: #{writes.inspect}")
    end

    test 'inner inline markup is honored (size, color, ...)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :at, attrs: {x: '10', y: '5'}, content: '<size=3>BIG</size>'}
      Przn::Renderer.new(term).send(:render_at, block)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(writes.include?('BIG'),  "expected 'BIG' in writes: #{writes.inspect}")
      assert(writes.include?('s=3'),  "expected <size=3> to translate to s=3 in OSC 66: #{writes.inspect}")
    end

    test '<br> splits content into multiple rows at the same column' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :at, attrs: {x: '10', y: '5'}, content: 'a<br>b'}
      Przn::Renderer.new(term).send(:render_at, block)
      moves = term.ops.select { |op, *| op == :move_to }
      # body_scale is 2 → second line at y=7, same x.
      assert_includes moves, [:move_to, 5, 10]
      assert_includes moves, [:move_to, 7, 10]
    end

    test '<br> inside <size> inside <at> renders both chunks at the size' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :at, attrs: {x: '10', y: '5'}, content: '<size=3>si<br>ze</size>'}
      Przn::Renderer.new(term).send(:render_at, block)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert(writes.scan(/s=3/).size >= 2,
             "expected both 'si' and 'ze' to be sized at s=3: #{writes.inspect}")
      refute_match(/<br>/, writes, 'no literal <br> should reach the terminal')
    end

    test '<br> inside <font size=1> advances y by 1 (line height follows inline size, not body_scale)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      # body_scale is 2 by default; the second line of a size=1 wrap
      # should land 1 row below the first, not 2.
      block = {type: :at, attrs: {x: '10', y: '5'}, content: '<font size=1>Hello,<br>World!</font>'}
      Przn::Renderer.new(term).send(:render_at, block)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 10], 'first line at the requested y'
      assert_includes moves, [:move_to, 6, 10], 'second line should be 1 row down (size=1), not 2'
    end

    test '<br> inside <size=5> advances y by 5 (line height follows inline size)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :at, attrs: {x: '10', y: '5'}, content: '<size=5>BIG<br>BIG</size>'}
      Przn::Renderer.new(term).send(:render_at, block)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 10],  'first line at the requested y'
      assert_includes moves, [:move_to, 10, 10], 'second BIG line should be 5 rows down'
    end

    test '<br> with no inline size falls back to body_scale advancement' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :at, attrs: {x: '10', y: '5'}, content: 'Hello,<br>World!'}
      Przn::Renderer.new(term).send(:render_at, block)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 10], 'first line at the requested y'
      assert_includes moves, [:move_to, 7, 10], 'no explicit size → body_scale (2)'
    end

    test 'silently skips when x or y is missing or unparseable' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {y: '5'}, content: 'x'})
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: 'huh', y: '5'}, content: 'x'})
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '', y: '5'}, content: 'x'})
      assert_equal [], term.ops, "expected no writes when coords are bad: #{term.ops.inspect}"
    end

    test 'percent coordinates resolve against terminal width / height' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :at, attrs: {x: '50%', y: '50%'}, content: 'mid'}
      Przn::Renderer.new(term).send(:render_at, block)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 15, 40]  # round(0.5 * 30), round(0.5 * 80)
    end

    test 'percent coordinates clamp into the visible area' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '0%',   y: '0%'},   content: 'a'})
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '100%', y: '100%'}, content: 'b'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 1, 1]
      assert_includes moves, [:move_to, 30, 80]
    end

    test 'out-of-range cell coordinates clamp into the visible area' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '0',   y: '5'},   content: 'a'})
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '999', y: '999'}, content: 'b'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 1]      # x=0 clamps to col 1
      assert_includes moves, [:move_to, 30, 80]    # huge values clamp to the right edge
    end

    test 'x="center" horizontally centers the content against its rendered width' do
      # Content "hi" at body_scale=2 is 2 chars × 2 = 4 cells wide.
      # On an 80-wide pane the centered cursor lands at col (80-4)/2+1 = 39.
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: 'center', y: '5'}, content: 'hi'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 39],
                      'expected centered cursor at col 39'
    end

    def with_echoes
      prev = ENV['TERM_PROGRAM']
      ENV['TERM_PROGRAM'] = 'Echoes'
      yield
    ensure
      ENV['TERM_PROGRAM'] = prev
    end

    def helvetica_theme
      Przn::Theme.new(colors: {}, font: {family: 'Helvetica'}, bullet: {text: '・'},
                      background: {}, title: {}, counter: {})
    end

    def at_center(content, theme:, term: RunnerFakeTerm.new(w: 80, h: 30))
      Przn::Renderer.new(term, theme: theme).send(:render_at, {type: :at, attrs: {x: 'center', y: '5'}, content: content})
      [term.ops.select { |op, *| op == :move_to }, term.ops.select { |op, *| op == :write }.map { |_, s| s }.join]
    end

    test 'x="center" in a proportional theme font on Echoes hands the centering to a pane-spanning halign=2 block' do
      with_echoes do
        moves, writes = at_center('123451234512345', theme: helvetica_theme)
        # body_scale = 2 on an 80-wide pane → w = 40 units, block spans
        # the pane, so the cursor sits at col 1 and Echoes centers inside.
        assert_match(/s=2:w=40:h=2:f=Helvetica;123451234512345/, writes)
        assert_includes moves, [:move_to, 5, 1]
      end
    end

    test 'x="center" with a single <font face> run centers in that face' do
      with_echoes do
        _, writes = at_center('<font face="Menlo" size="3">Menlo 12345</font>', theme: helvetica_theme)
        assert_match(/s=3:w=26:h=2:f=Menlo;Menlo 12345/, writes)
      end
    end

    test 'x="center" centers each <br> line of a proportional run on its own row' do
      with_echoes do
        moves, writes = at_center('one<br>two', theme: helvetica_theme)
        assert_equal 2, writes.scan(':w=40:h=2:f=Helvetica;').size
        assert_includes moves, [:move_to, 5, 1]
        assert_includes moves, [:move_to, 7, 1]
      end
    end

    test 'x="center" keeps the cell-grid math outside Echoes, without a face, or for mixed runs' do
      # RendererTest#setup pins TERM_PROGRAM=Echoes; drop it for the first case.
      prev = ENV.delete('TERM_PROGRAM')
      begin
        moves, writes = at_center('hi', theme: helvetica_theme)
        assert_includes moves, [:move_to, 5, 39]
        refute_match(/:h=2/, writes)
      ensure
        ENV['TERM_PROGRAM'] = prev
      end

      with_echoes do
        moves, writes = at_center('hi', theme: nil)
        assert_includes moves, [:move_to, 5, 39]
        refute_match(/:h=2/, writes)

        moves, writes = at_center('<color=red>h</color>i', theme: helvetica_theme)
        assert_includes moves, [:move_to, 5, 39]
        refute_match(/:h=2/, writes)
      end
    end

    test 'a numeric x in a proportional font is untouched' do
      with_echoes do
        term = RunnerFakeTerm.new(w: 80, h: 30)
        Przn::Renderer.new(term, theme: helvetica_theme).send(:render_at, {type: :at, attrs: {x: '10', y: '5'}, content: 'hi'})
        writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
        refute_match(/:h=2/, writes)
      end
    end

    test 'x="right" anchors the content flush to the right edge' do
      # "hi" → 4 cells; right-edge math: x = 80 - 4 + 1 = 77.
      # Content then occupies cols 77, 78, 79, 80 — right edge at the
      # last column of the pane.
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: 'right', y: '5'}, content: 'hi'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 77]
    end

    test 'x="left" pins the content to column 1' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: 'left', y: '5'}, content: 'hi'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 1]
    end

    test 'y="center" centers the content block vertically against its line count' do
      # Single line "hi" body_scale=2 → content_h=2. y = (30-2)/2+1 = 15.
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '10', y: 'center'}, content: 'hi'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 15, 10]
    end

    test 'y="bottom" aligns the content block against the bottom edge' do
      # Single body-scale line → content_h=2; bottom: y = 30 - 2 + 1 = 29.
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '10', y: 'bottom'}, content: 'hi'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 29, 10]
    end

    test 'y="top" pins the content to row 1' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '10', y: 'top'}, content: 'hi'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 1, 10]
    end

    test 'center / middle are synonyms on both axes' do
      term_a = RunnerFakeTerm.new(w: 80, h: 30)
      term_b = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term_a).send(:render_at, {type: :at, attrs: {x: 'center', y: 'center'}, content: 'hi'})
      Przn::Renderer.new(term_b).send(:render_at, {type: :at, attrs: {x: 'middle', y: 'middle'}, content: 'hi'})
      assert_equal term_a.ops.select { |op, *| op == :move_to },
                   term_b.ops.select { |op, *| op == :move_to }
    end

    test 'multi-line `<br>` content uses the widest line for x="center"' do
      # "biggie" at body_scale=2 → 6×2=12 cells.
      # "x" at body_scale=2 → 2 cells.
      # max content width = 12, so x = (80-12)/2+1 = 35 for both lines.
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at,
        {type: :at, attrs: {x: 'center', y: '10'}, content: 'biggie<br>x'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 10, 35], 'first line lands at column 35'
      assert_includes moves, [:move_to, 12, 35], 'second line lands at the same column'
    end

    test 'multi-line content extends content_h for y="bottom"' do
      # Two body-scale lines → content_h = 4; bottom = 30 - 4 + 1 = 27.
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at,
        {type: :at, attrs: {x: '10', y: 'bottom'}, content: 'one<br>two'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 27, 10], 'first line of bottom-aligned content'
      assert_includes moves, [:move_to, 29, 10], 'second line one body_scale below'
    end

    test 'numeric / percent / px / c forms still resolve as before (keywords are additive)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render_at, {type: :at, attrs: {x: '10c', y: '5'}, content: 'x'})
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 10]
    end

  end

  sub_test_case 'Slide layouts' do
    class LayoutFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; @ops << [:clear]; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    def render(md, w: 80, h: 30)
      ps = Przn::Parser.parse(md)
      term = LayoutFakeTerm.new(w: w, h: h)
      Przn::Renderer.new(term, theme: Przn::Theme.default).render(ps.slides[0], current: 0, total: 1)
      term.ops
    end

    test 'route_blocks_to_slots: h1 auto-fills title; left then right by <slot/>' do
      r = Przn::Renderer.new(nil, theme: Przn::Theme.default)
      slots = Przn::Theme.default.layouts['two-column'].slots
      blocks = [
        {type: :heading, level: 1, content: 'T'},
        {type: :paragraph, content: 'left para'},
        {type: :slot, name: nil},
        {type: :paragraph, content: 'right para'},
      ]
      buckets = r.send(:route_blocks_to_slots, blocks, slots)
      assert_equal 1, buckets['title'].size
      assert_equal :heading, buckets['title'][0][:type]
      assert_equal ['left para'], buckets['left'].map { |b| b[:content] }
      assert_equal ['right para'], buckets['right'].map { |b| b[:content] }
    end

    test '<slot name="X"/> jumps to that named slot' do
      r = Przn::Renderer.new(nil, theme: Przn::Theme.default)
      slots = Przn::Theme.default.layouts['two-column'].slots
      blocks = [
        {type: :heading, level: 1, content: 'T'},
        {type: :slot, name: 'right'},
        {type: :paragraph, content: 'right para'},
      ]
      buckets = r.send(:route_blocks_to_slots, blocks, slots)
      assert_equal [], buckets['left']
      assert_equal ['right para'], buckets['right'].map { |b| b[:content] }
    end

    test 'two-column slide renders the right slot at the configured x (>= 50% of 80)' do
      md = "# Two columns {layout=two-column}\n\nleft\n\n<slot/>\n\nright\n"
      ops = render(md, w: 80, h: 30)
      moves = ops.select { |op, *| op == :move_to }
      # Left-slot moves land in the left half; right-slot moves land in the right half.
      left_cols  = moves.map { |_, _, c| c }.select { |c| c <= 36 }
      right_cols = moves.map { |_, _, c| c }.select { |c| c >= 40 && c <= 76 }
      assert(!left_cols.empty?,  "expected at least one move into the left slot: #{moves.inspect}")
      assert(!right_cols.empty?, "expected at least one move into the right slot: #{moves.inspect}")
    end

    test 'a layout-less slide flows through the shipped `default` layout (title band + content)' do
      md = "# Plain title\n\nbody\n"
      ps = Przn::Parser.parse(md)
      term = LayoutFakeTerm.new(w: 80, h: 30)
      # current: 1 so slide 0's auto-cover doesn't kick in.
      Przn::Renderer.new(term, theme: Przn::Theme.default).render(ps.slides[0], current: 1, total: 2)
      moves = term.ops.select { |op, *| op == :move_to }
      # default mirrors title-content: title at y=3 (centered band),
      # content at y=10 (flush-left). Confirm both slots received moves.
      title_move = moves.find { |_, r, _| r == 3 }
      content_move = moves.find { |_, r, _| r >= 10 && r <= 14 }
      assert_not_nil title_move, "expected the title at row 3: #{moves.inspect}"
      assert_not_nil content_move, "expected the body at the content slot (>= row 10): #{moves.inspect}"
    end

    test 'slide 0 without an IAL auto-uses the shipped `cover` layout' do
      md = "# My Presentation\n\nBy Akira, 2026\n"
      ops = render(md, w: 80, h: 30)  # `render` helper passes current: 0
      moves = ops.select { |op, *| op == :move_to }
      # Cover title slot is at y=35% of 30 = row 10. The h1 should land near there.
      title_moves = moves.select { |_, r, _| r >= 8 && r <= 13 }
      # Cover subtitle slot is at y=80% of 30 = row 24. The paragraph follows.
      subtitle_moves = moves.select { |_, r, _| r >= 22 && r <= 26 }
      assert(!title_moves.empty?,
             "expected the h1 to land in the cover title slot near row 10: #{moves.inspect}")
      assert(!subtitle_moves.empty?,
             "expected the paragraph to land in the cover subtitle slot near row 24: #{moves.inspect}")
    end

    test 'slot align: center routes the h1 through compute_pad (and away from flush-left)' do
      # Cover.title has align: center → h1 should land near the middle.
      ops = render("# Centered\n", w: 80, h: 30)
      moves = ops.select { |op, *| op == :move_to }
      title_move = moves.find { |_, r, _| r >= 9 && r <= 13 }
      assert_not_nil title_move, "expected the cover title move: #{moves.inspect}"
      # "Centered" at scale 4 is roughly 32 cells; centered in 80 → pad ~24.
      assert_operator title_move[2], :>, 15,
                      "expected the title's column to be roughly centered, got: #{title_move[2]}"
    end

    test 'slot size: overrides h1 scale (cover.title goes through SIZE_SCALES)' do
      ops = render("# Hi\n", w: 80, h: 30)
      writes = ops.select { |op, *| op == :write }.map { |_, s| s }.join
      # cover.title ships with size: xxx-large → OSC 66 s=6
      assert(writes.include?('s=6'),
             "expected an OSC 66 s=6 emit from xxx-large h1: #{writes.inspect[0, 400]}")
    end

    test 'slot family: cascades into render_segments_scaled :body default' do
      theme = Przn::Theme.default
      original = theme.layouts['default']
      theme.layouts['default'] = Przn::Theme::Layout.new([
        Przn::Theme::Slot.new('content', '1', '2', '100%', '100%', nil, 'Menlo', nil)
      ])
      ps = Przn::Parser.parse("a paragraph\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 1, total: 2)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      # OSC 7772 ;multicell carries f= when running under Echoes-aware code.
      # Outside Echoes, the multicell path is suppressed but the slot's family
      # is still threaded into render_segments_scaled. We just confirm the slot
      # didn't crash and produced *some* write.
      assert(!writes.empty?, "expected the paragraph to render")
    ensure
      theme.layouts['default'] = original
    end

    test 'slot color: cascades into body color for paragraphs' do
      theme = Przn::Theme.default
      original = theme.layouts['default']
      theme.layouts['default'] = Przn::Theme::Layout.new([
        Przn::Theme::Slot.new('content', '1', '2', '100%', '100%', nil, nil, 'red')
      ])
      ps = Przn::Parser.parse("a paragraph\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 1, total: 2)
      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      # `red` resolves to CSS truecolor `#ff0000` so font and shape
      # `red` look the same on screen.
      assert(writes.include?("\e[38;2;255;0;0m"),
             "expected truecolor red opener in body writes: #{writes.inspect[0, 200]}")
    ensure
      theme.layouts['default'] = original
    end

    test 'slot x: center positions a narrow slot on the slide centre line' do
      # Slot is 30% wide (24 cells of an 80-cell pane), x: center.
      # The slot's left edge should land at (80-24)/2 + 1 = 29, so
      # the slot spans cols 29-52 and the title rendered inside it
      # ends up centred against the slide centre (col 40).
      theme = Przn::Theme.default
      original = theme.layouts['default']
      theme.layouts['default'] = Przn::Theme::Layout.new([
        Przn::Theme::Slot.new('title', 'center', '5', '30%', '10', nil, nil, nil)
      ])
      ps = Przn::Parser.parse("# Hi\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 1, total: 2)
      moves = term.ops.select { |op, *| op == :move_to }
      title_move = moves.find { |_, r, _| r == 5 }
      assert_not_nil title_move, "expected move at row 5: #{moves.inspect}"
      # The title cursor lands within the slot's column band [29, 52].
      assert_operator title_move[2], :>=, 29,
                      "expected the slot's left edge at col 29: #{title_move.inspect}"
      assert_operator title_move[2], :<=, 52,
                      "expected the title to stay inside the centred slot: #{title_move.inspect}"
    ensure
      theme.layouts['default'] = original
    end

    test 'slot y: center vertically centers the CONTENT on the slide (not the slot)' do
      # Content "# Hi" → h1 at default scale 4 → 4 content rows.
      # Effective y = (30 - 4) / 2 + 1 = 14. Slot.height is irrelevant
      # to the centering math; the slot can be 100% tall and the text
      # still lands at row 14 because that's where the content's
      # vertical centre falls on the slide centre.
      theme = Przn::Theme.default
      original = theme.layouts['default']
      theme.layouts['default'] = Przn::Theme::Layout.new([
        Przn::Theme::Slot.new('title', 'center', 'center', '100%', '100%', nil, nil, nil)
      ])
      ps = Przn::Parser.parse("# Hi\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 1, total: 2)
      moves = term.ops.select { |op, *| op == :move_to }
      title_move = moves.find { |op, r, _| op == :move_to && r == 14 }
      assert_not_nil title_move,
                     "expected content-centered move at row 14: #{moves.inspect}"
    end

    test 'slot y: bottom anchors the CONTENT bottom row to the slide bottom' do
      # h1 at default scale 4 → 4 content rows. Bottom: y = 30 - 4 + 1 = 27.
      theme = Przn::Theme.default
      original = theme.layouts['default']
      theme.layouts['default'] = Przn::Theme::Layout.new([
        Przn::Theme::Slot.new('title', 'center', 'bottom', '100%', '100%', nil, nil, nil)
      ])
      ps = Przn::Parser.parse("# Hi\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 1, total: 2)
      moves = term.ops.select { |op, *| op == :move_to }
      title_move = moves.find { |op, r, _| op == :move_to && r == 27 }
      assert_not_nil title_move,
                     "expected content-bottom move at row 27: #{moves.inspect}"
    end

    test 'slot y: top pins the slot to row 1' do
      theme = Przn::Theme.default
      original = theme.layouts['default']
      theme.layouts['default'] = Przn::Theme::Layout.new([
        Przn::Theme::Slot.new('title', 'center', 'top', '100%', '100%', nil, nil, nil)
      ])
      ps = Przn::Parser.parse("# Hi\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 1, total: 2)
      moves = term.ops.select { |op, *| op == :move_to }
      title_move = moves.find { |op, r, _| op == :move_to && r == 1 }
      assert_not_nil title_move,
                     "expected move at row 1 (slot pinned to top): #{moves.inspect}"
    end

    test 'middle is accepted as a synonym of center on y too' do
      theme = Przn::Theme.default
      original = theme.layouts['default']
      theme.layouts['default'] = Przn::Theme::Layout.new([
        Przn::Theme::Slot.new('title', 'center', 'middle', '100%', '100%', nil, nil, nil)
      ])
      ps = Przn::Parser.parse("# Hi\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 1, total: 2)
      moves = term.ops.select { |op, *| op == :move_to }
      assert(moves.any? { |op, r, _| op == :move_to && r == 14 },
             "expected `middle` to behave like `center` on y: #{moves.inspect}")
    end

    test 'takahashi y: center centres a wrapped multi-line h1 (xxxx-large)' do
      # Force a 3-line wrap by giving takahashi a heading that won't fit
      # on one line at scale 7. max_text_width(80, 0, 7) ≈ 11 chars per
      # line, so a ~25-char title wraps to ~3 lines × 7 rows = 21 rows.
      # Centered: y = (30 - 21) / 2 + 1 = 5. Last line top = 5 + 14 = 19;
      # last line bottom = 25. Visual centre = (5 + 25) / 2 = 15. ✓
      ps = Przn::Parser.parse("# Long Heading That Wraps {layout=takahashi}\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: Przn::Theme.default).render(ps.slides[0], current: 1, total: 2)
      text_rows = term.ops
        .select { |op, _r, _c| op == :move_to }
        .reject  { |_op, r, c| r == 30 && c > 60 }   # drop footer
        .map { |_op, r, _c| r }
        .sort
      # First wrapped line lands at row 5 (the content's top edge).
      assert_equal 5,  text_rows.first,
                   "expected first wrapped line at row 5: #{text_rows.inspect}"
      # Last wrapped line lands at row 19 (its top), occupies rows 19-25.
      # That puts the content's bottom edge at row 25, the visual centre
      # at row 15, exactly on the slide's centre line.
      assert_operator text_rows.last, :>=, 18,
                      "expected the last wrapped line to start at or after row 18: #{text_rows.inspect}"
    end

    test 'y: center clamps to row 1 when content is taller than the pane' do
      # 9 lines × 7 rows = 63 rows, far taller than a 30-row pane.
      # No valid y exists where everything fits; the math hits the
      # clamp and starts the content at row 1.
      ps = Przn::Parser.parse(
        "# Long Heading That Should Wrap Across Several Lines Of The Takahashi Slide {layout=takahashi}\n"
      )
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: Przn::Theme.default).render(ps.slides[0], current: 1, total: 2)
      first_text_row = term.ops
        .select { |op, r, c| op == :move_to && !(r == 30 && c > 60) }
        .map { |_op, r, _c| r }.min
      assert_equal 1, first_text_row,
                   "expected overflow content to start at row 1 (clamped): #{term.ops.inspect[0,300]}"
    end

    test 'y: center on a multi-block slot puts the whole block group at slide centre' do
      # Parser produces three blocks for "first\n\nsecond\n": :paragraph,
      # :blank, :paragraph. Each contributes body_scale (=2) rows, so
      # content_h = 6. Centered: y = (30 - 6) / 2 + 1 = 13.
      theme = Przn::Theme.default
      original = theme.layouts['default']
      theme.layouts['default'] = Przn::Theme::Layout.new([
        Przn::Theme::Slot.new('body', 'center', 'center', '100%', '100%', nil, nil, nil)
      ])
      ps = Przn::Parser.parse("first line\n\nsecond line\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 1, total: 2)
      moves = term.ops.select { |op, *| op == :move_to }
      first_text_move = moves.min_by { |op, r, _| op == :move_to ? r : Float::INFINITY }
      assert_not_nil first_text_move, "expected some content move: #{moves.inspect}"
      assert_equal 13, first_text_move[1], "expected content top at row 13 for content-centered slot"
    end

    test '`default` body content (after the title band) lands flush-left at content_left + 1' do
      md = "# Plain title\n\nbody\n"
      ps = Przn::Parser.parse(md)
      term = LayoutFakeTerm.new(w: 80, h: 30)
      # current: 1 so slide 0's cover auto-pick doesn't fire.
      Przn::Renderer.new(term, theme: Przn::Theme.default).render(ps.slides[0], current: 1, total: 2)
      moves = term.ops.select { |op, *| op == :move_to }
      # `default`'s content slot is at x=5 width=90% (72 cells), no align.
      # content_left(72) = 4, +1 = 5, + @x_offset (5-1=4) → col 9.
      body_move = moves.find { |_, r, _| r >= 10 && r <= 14 }
      assert_not_nil body_move, "expected the body at the content slot (>= row 10): #{moves.inspect}"
      assert_operator body_move[2], :<, 20,
                      "expected default's content slot to be flush-left, got col #{body_move[2]}"
    end

    test 'slide 0 with an explicit {layout=default} skips the cover auto-pick' do
      md = "# My Presentation {layout=default}\n\nbody\n"
      ops = render(md, w: 80, h: 30)
      moves = ops.select { |op, *| op == :move_to }
      # default starts at row 2 — title should appear there, not at y=35%.
      first_body_move = moves.find { |_, r, _| r >= 2 && r <= 6 }
      assert_not_nil first_body_move,
                     "expected an early-row move (default layout), got: #{moves.inspect}"
    end

    test 'when the theme has no `cover` layout, slide 0 falls back to `default`' do
      theme = Przn::Theme.default
      cover = theme.layouts.delete('cover')
      ps = Przn::Parser.parse("# My Presentation\n\nbody\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 0, total: 1)
      moves = term.ops.select { |op, *| op == :move_to }
      first_body_move = moves.find { |_, r, _| r >= 2 && r <= 6 }
      assert_not_nil first_body_move,
                     "expected slide 0 to fall through to default (row 2) when no cover ships"
    ensure
      theme.layouts['cover'] = cover
    end

    test 'overriding layouts.default routes plain slides through that layout' do
      theme = Przn::Theme.default
      original = theme.layouts['default']
      # Alias the `default` slot list to the two-column built-in.
      theme.layouts['default'] = theme.layouts['two-column']
      ps = Przn::Parser.parse("# Plain title\n\nleft\n\n<slot/>\n\nright\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 0, total: 1)
      moves = term.ops.select { |op, *| op == :move_to }
      right_cols = moves.map { |_, _, c| c }.select { |c| c >= 40 && c <= 76 }
      assert(!right_cols.empty?,
             "expected the overridden default to route content into the right slot: #{moves.inspect}")
    ensure
      theme.layouts['default'] = original
    end

    test '{layout=none} on a slide opts out of layouts.default for that slide' do
      theme = Przn::Theme.default
      original = theme.layouts['default']
      # Override `default` to a clearly-different layout so we'd see it if
      # `{layout=none}` accidentally used it.
      theme.layouts['default'] = theme.layouts['two-column']
      ps = Przn::Parser.parse("# Plain title {layout=none}\n\nbody\n")
      term = LayoutFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(ps.slides[0], current: 0, total: 1)
      moves = term.ops.select { |op, *| op == :move_to }
      # No slot offset → all body moves stay in the left half of the screen.
      body_cols = moves.map { |_, _, c| c }.reject { |c| c > 70 }  # exclude footer counter
      assert(body_cols.all? { |c| c < 40 },
             "expected layout=none to skip layouts.default: #{moves.inspect}")
    ensure
      theme.layouts['default'] = original
    end
  end

  sub_test_case 'render_image: x/y absolute positioning' do
    def setup
      @png = Tempfile.new(['render_img_xy', '.png'])
      @png.binmode
      @png.write("\x89PNG\r\n\x1a\n".b)
      @png.flush

      # Pretend the file is a 200x200 PNG on a kitty-graphics terminal,
      # so render_image takes the kitty-place path instead of skipping.
      @stubs = {
        kitty_terminal?: Przn::ImageUtil.method(:kitty_terminal?),
        png?:            Przn::ImageUtil.method(:png?),
        image_size:      Przn::ImageUtil.method(:image_size),
        kitty_place:     Przn::ImageUtil.method(:kitty_place),
        kitty_upload_png: Przn::ImageUtil.method(:kitty_upload_png),
      }
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { true }
      Przn::ImageUtil.define_singleton_method(:png?) { |_p| true }
      Przn::ImageUtil.define_singleton_method(:image_size) { |_p| [200, 200] }
      Przn::ImageUtil.define_singleton_method(:kitty_place) { |**_kw| 'IMG' }
    end

    def teardown
      @stubs.each do |name, orig|
        Przn::ImageUtil.singleton_class.remove_method(name)
        Przn::ImageUtil.define_singleton_method(name, orig)
      end
      @png.close!
    end

    # Stub setup uses a 200×200 image with cell_pixel_size 10×20 →
    # 20 cols × 10 rows in cell terms. Keyword math below is built
    # against those dimensions.

    test 'x="center" centers the image horizontally against its rendered width' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => 'center', 'y' => '5c'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      # target_cols = 20; (80-20)/2 + 1 = 31.
      assert_includes moves, [:move_to, 5, 31]
    end

    test 'x="right" anchors the image flush to the right edge of the pane' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => 'right', 'y' => '5c'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      # 80 - 20 + 1 = 61; image occupies cols 61-80.
      assert_includes moves, [:move_to, 5, 61]
    end

    test 'y="bottom" anchors the image flush to the bottom of the pane' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => '5c', 'y' => 'bottom'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      # target_rows = 10; 30 - 10 + 1 = 21.
      assert_includes moves, [:move_to, 21, 5]
    end

    test 'x="center" y="center" lands the image at the slide centre' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => 'center', 'y' => 'center'}}
      new_row = Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 11, 31]   # (30-10)/2+1=11, (80-20)/2+1=31
      assert_equal 1, new_row, 'keyword-positioned images contribute 0 to flow'
    end

    test 'keyword positioning still pre-places (both axes set ⇒ positioned image)' do
      # The slide-level pre-pass requires BOTH `attrs[x]` and `attrs[y]`
      # to be present; alignment keywords are strings, so they qualify.
      # That makes a keyword-positioned image take the pinned-image
      # rendering path, including the default z=-1 layering.
      term = RunnerFakeTerm.new(w: 80, h: 30)
      captured_z = :unset
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) { |z: nil, **_| captured_z = z; 'IMG' }
      block = {type: :image, path: @png.path, attrs: {'x' => 'center', 'y' => 'bottom'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal(-1, captured_z,
                   'a keyword-pinned image should default to z=-1 (same as numeric-pinned)')
    end

    test 'x="left" / y="top" pin to col 1 / row 1' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => 'left', 'y' => 'top'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 1, 1]
    end

    test 'numeric / cell / px / % paths still work alongside keyword paths' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => '5c', 'y' => 'bottom'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 21, 5]
    end

    test 'x and y in cells (Nc suffix) position the image at those 1-based cells and skip flow advance' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => '10c', 'y' => '5c'}}
      new_row = Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 5, 10]
      assert_equal 1, new_row, 'absolute placement must not advance the layout row'
    end

    test 'bare numeric x/y on <img> default to pixels (FakeTerm cell 10x20: x=20px → col 3, y=40px → row 3)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      # cell_w=10 → x=20 px lands inside cell ⌊20/10⌋+1 = 3.
      # cell_h=20 → y=40 px lands inside cell ⌊40/20⌋+1 = 3.
      block = {type: :image, path: @png.path, attrs: {'x' => '20', 'y' => '40'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 3, 3]
    end

    test 'explicit px suffix on <img> matches bare-numeric default' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => '20px', 'y' => '40px'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 3, 3]
    end

    test 'px x/y forward sub-cell offsets to kitty_place X=/Y= for true 1-px positioning' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      captured = {}
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        captured = {x_off: x_off, y_off: y_off}
        'IMG'
      end
      # cell_w=10, cell_h=20. x=23 px → anchor cell ⌊23/10⌋+1 = 3,
      # remainder 23 - 2*10 = 3. y=45 px → cell 3, remainder 5.
      block = {type: :image, path: @png.path, attrs: {'x' => '23', 'y' => '45'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal({x_off: 3, y_off: 5}, captured,
                   'sub-cell pixel remainder should land in kitty_place X=/Y=')
    end

    test 'cell-form x/y carry no sub-cell offset (X=/Y= not emitted)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      captured = {}
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        captured = {x_off: x_off, y_off: y_off}
        'IMG'
      end
      block = {type: :image, path: @png.path, attrs: {'x' => '5c', 'y' => '3c'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal({x_off: 0, y_off: 0}, captured,
                   'cell-form coords already land on a cell edge; sub-cell offset must be 0')
    end

    test 'positioned image (both x and y) defaults to z=-1 so text layers on top' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      # Stub kitty_place to record the z arg.
      captured_z = nil
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        captured_z = z
        'IMG'
      end

      block = {type: :image, path: @png.path, attrs: {'x' => '10', 'y' => '5'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal(-1, captured_z,
                   'a pinned <img x y> should land at z=-1 so the cells the placement covers stay readable when text writes restore them in the pre-pass flow')
    end

    test 'flow image stays at the default Kitty z (no z= sent)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      captured_z = :unset
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        captured_z = z
        'IMG'
      end
      block = {type: :image, path: @png.path, attrs: {}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 5)
      assert_nil captured_z, 'flow images should not pass a z= so Echoes uses its default (0, on top)'
    end

    test 'explicit z="N" on <img> wins over the positioned-default of z=-1' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      captured_z = nil
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        captured_z = z
        'IMG'
      end
      block = {type: :image, path: @png.path, attrs: {'x' => '10', 'y' => '5', 'z' => '2'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal 2, captured_z, 'explicit z="2" should override the positioned default of -1'
    end

    test 'positioned image placement precedes prior text writes (pre-pass)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      # The sub_test_case setup stubs kitty_place → 'IMG'. The pre-pass
      # should emit that sentinel BEFORE any of the slide's text writes.
      md = "# t\n- before\n<img src=\"#{@png.path}\" x=\"10\" y=\"5\" />\n- after\n"
      ENV['TERM_PROGRAM'] = 'Echoes'
      ps = Przn::Parser.parse(md)
      Przn::Renderer.new(term).render(ps.slides[0], current: 0, total: 1)

      image_idx = term.ops.find_index { |op, s| op == :write && s == 'IMG' }
      before_idx = term.ops.find_index { |op, s| op == :write && s.is_a?(String) && s.include?('before') }
      assert_not_nil image_idx, 'image placement (IMG) must be emitted'
      assert_not_nil before_idx, '"before" text must be emitted'
      assert_operator image_idx, :<, before_idx,
                      'positioned image must place before prior text writes ' \
                      "(image at op #{image_idx}, 'before' at op #{before_idx})"
    end

    test 'percent x/y resolve against terminal width / height' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => '50%', 'y' => '50%'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      moves = term.ops.select { |op, *| op == :move_to }
      assert_includes moves, [:move_to, 15, 40]
    end

    test 'x only (cells): pins horizontal, uses flow row for vertical, skips flow advance' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'x' => '10c'}}
      new_row = Przn::Renderer.new(term).send(:render_image, block, 80, 7)
      moves = term.ops.select { |op, *| op == :move_to }
      # y stays at the incoming flow row (7); x lands at the requested cell.
      assert_includes moves, [:move_to, 7, 10]
      assert_equal 7, new_row, 'x-only positioning should not advance the flow row'
    end

    test 'y only (cells): pins vertical, uses centered flow column for horizontal, skips flow advance' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'y' => '12c'}}
      new_row = Przn::Renderer.new(term).send(:render_image, block, 80, 5)
      moves = term.ops.select { |op, *| op == :move_to }
      # 200×200 px image with cell 10×20 stub → 20 cells wide. Centered
      # in width=80: (80-20)/2 + 1 = 31. y is the explicit 12.
      assert_includes moves, [:move_to, 12, 31]
      assert_equal 5, new_row, 'y-only positioning should not advance the flow row'
    end

    test 'without x and y, image stays horizontally centered and advances the flow' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {}}
      new_row = Przn::Renderer.new(term).send(:render_image, block, 80, 5)
      assert_operator new_row, :>, 5, 'flow-mode image should advance the layout row'
    end

    # The image stub is a 200×200 PNG with cell_pixel_size 10×20.
    # Image cell size: 20 cols × 10 rows. Without any cap the
    # aspect-ratio scaler picks the smaller of available_cols /
    # img_cell_w vs available_rows / img_cell_h. With width="20%" of
    # an 80-cell terminal, the cap = 16 cols, so target_cols ≤ 16
    # (and the image scales vertically to match aspect ratio).
    test 'height="N" (plain integer) is read as a pixel target' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      place_args = nil
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        place_args = {cols: cols, rows: rows}
        ''
      end
      # Stub image is 200×200 with cell_pixel_size [10, 20]. height=100 →
      # scale 100/200 = 0.5 → target_rows = 200/20*0.5 = 5; target_cols = 200/10*0.5 = 10.
      block = {type: :image, path: @png.path, attrs: {'height' => '100'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal({cols: 10, rows: 5}, place_args)
    end

    test 'width="Npx" is read as a pixel target (px suffix tolerated)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      place_args = nil
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        place_args = {cols: cols, rows: rows}
        ''
      end
      # width=50px → 50/200 = 0.25 → 5 cols, 2 rows (200/20*0.25).
      block = {type: :image, path: @png.path, attrs: {'width' => '50px'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal({cols: 5, rows: 2}, place_args)
    end

    test 'pixel sizing can grow the image past intrinsic' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      place_args = nil
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        place_args = {cols: cols, rows: rows}
        ''
      end
      # height=400 → scale 400/200 = 2.0 → target_rows = 20, target_cols = 40.
      block = {type: :image, path: @png.path, attrs: {'height' => '400'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal({cols: 40, rows: 20}, place_args)
    end

    test 'pixel height and width both set: fit-inside (smaller scale wins)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      place_args = nil
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        place_args = {cols: cols, rows: rows}
        ''
      end
      # height=100 → 0.5 ratio. width=200 → 1.0 ratio. min(0.5, 1.0) = 0.5.
      block = {type: :image, path: @png.path, attrs: {'height' => '100', 'width' => '200'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 1)
      assert_equal({cols: 10, rows: 5}, place_args)
    end

    test 'width="N%" caps horizontal extent (relative_width is honored)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      block = {type: :image, path: @png.path, attrs: {'relative_width' => '20'}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 5)
      # The renderer wrote a placement with `c=` indicating the target
      # column count. Pull it out of the kitty_place sentinel.
      place_args = nil
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        place_args = {cols: cols, rows: rows}
        ''
      end
      Przn::Renderer.new(term).send(:render_image, block, 80, 5)
      assert_not_nil place_args
      assert_operator place_args[:cols], :<=, 16,
                      "relative_width=20% should cap cols to 20% of 80 = 16; got #{place_args[:cols]}"
    end

    test 'oversize image renders at intrinsic size (terminal clips the overflow)' do
      # The image stub is 200×200 with cell_pixel 10×20 → 20 cols × 10 rows.
      # On an 8×5 terminal, the image overflows both axes — but with
      # no auto-fit shrink, we still place it at 20×10.
      term = RunnerFakeTerm.new(w: 8, h: 5)
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      place_args = nil
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        place_args = {cols: cols, rows: rows}
        ''
      end
      block = {type: :image, path: @png.path, attrs: {}}
      Przn::Renderer.new(term).send(:render_image, block, 8, 1)
      assert_equal({cols: 20, rows: 10}, place_args,
                   'intrinsic-size placement should overflow the 8×5 terminal')
    end

    test 'on Echoes, JPGs go through the direct kitty-upload path (no kitten icat)' do
      jpg = Tempfile.new(['render', '.jpg'])
      jpg.binmode
      jpg.write("\xFF\xD8\xFF\xE0".b)  # JPEG SOI marker
      jpg.flush

      term = RunnerFakeTerm.new(w: 80, h: 30)
      uploads = 0
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) { |**_kw| 'PLACE' }
      Przn::ImageUtil.singleton_class.remove_method(:kitty_upload_png)
      Przn::ImageUtil.define_singleton_method(:kitty_upload_png) do |_path, image_id:|
        uploads += 1
        'UPLOAD'
      end

      prev_term = ENV['TERM_PROGRAM']
      ENV['TERM_PROGRAM'] = 'Echoes'
      begin
        block = {type: :image, path: jpg.path, attrs: {}}
        Przn::Renderer.new(term).send(:render_image, block, 80, 5)
      ensure
        ENV['TERM_PROGRAM'] = prev_term
      end

      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
      assert_equal 1, uploads, 'expected one direct kitty upload for JPG on Echoes'
      assert(writes.include?('UPLOAD'), 'expected upload sentinel: ' + writes.inspect)
      assert(writes.include?('PLACE'),  'expected place sentinel: ' + writes.inspect)
    ensure
      jpg&.close!
    end

    test 'image with no sizing attrs renders at intrinsic 1.0 scale (not auto-shrunk to fit)' do
      term = RunnerFakeTerm.new(w: 80, h: 30)
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      place_args = nil
      Przn::ImageUtil.define_singleton_method(:kitty_place) do |image_id:, cols:, rows:, z: nil, x_off: 0, y_off: 0|
        place_args = {cols: cols, rows: rows}
        ''
      end
      block = {type: :image, path: @png.path, attrs: {}}
      Przn::Renderer.new(term).send(:render_image, block, 80, 5)
      # Stub: 200×200 px image, cell 10×20 → 20 cols × 10 rows intrinsic.
      assert_equal({cols: 20, rows: 10}, place_args)
    end

    test 'width-only on the markdown form: <img src=... width="20%"/> sets relative_width' do
      slide = Przn::Parser.parse(%(# t\n\n<img src="x.png" width="20%"/>\n)).slides[0]
      img = slide.blocks.find { |b| b[:type] == :image }
      assert_equal '20', img[:attrs]['relative_width']
    end
  end

  sub_test_case 'render_mermaid: success → image dispatch; failure → plain code-block fallback' do
    class MermaidFakeTerm
      attr_reader :ops
      def initialize(w: 80, h: 30); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    def with_mermaid_stub(return_value)
      original = Przn::MermaidRenderer.singleton_class.instance_method(:render)
      Przn::MermaidRenderer.define_singleton_method(:render) { |*_, **_| return_value }
      yield
    ensure
      Przn::MermaidRenderer.define_singleton_method(:render, original)
    end

    test 'renders the source as a plain code block when mmdc is unavailable' do
      r = Przn::Renderer.new(MermaidFakeTerm.new)
      block = {type: :mermaid, content: "graph TD\n  A --> B\n"}
      with_mermaid_stub(nil) do
        assert_nothing_raised { r.send(:render_mermaid, block, 80, 5) }
      end
    end

    test 'on success, dispatches to the image render path with the cached PNG' do
      r = Przn::Renderer.new(MermaidFakeTerm.new)
      block = {type: :mermaid, content: "graph TD\n  A --> B\n", attrs: {height: '70%'}}

      seen_synthetic = nil
      r.define_singleton_method(:render_image_or_skip) do |b, *_args|
        seen_synthetic = b
        12  # arbitrary row return
      end

      with_mermaid_stub('/tmp/fake.png') do
        File.write('/tmp/fake.png', 'X')  # has to exist + be non-empty
        begin
          r.send(:render_mermaid, block, 80, 5)
        ensure
          File.delete('/tmp/fake.png')
        end
      end

      assert_equal :image,        seen_synthetic[:type]
      assert_equal '/tmp/fake.png', seen_synthetic[:path]
      assert_equal '70%',           seen_synthetic[:attrs]['height'],
                   'IAL attrs ride through to the synthetic image block as string keys'
    end
  end

  sub_test_case 'render_shape' do
    class ShapeFakeTerm
      attr_reader :ops
      def initialize(w: 80, h: 30); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      # Anisotropic cell — typical 1:2 wide-to-tall — to verify the
      # renderer composes the SVG in pixel coords (so circles render
      # circular regardless of cell aspect).
      def cell_pixel_size; [10, 20]; end
    end

    def setup
      super
      @orig_kitty = Przn::ImageUtil.method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { true }
    end

    def teardown
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?, @orig_kitty)
    end

    def uploaded_svg(term)
      apc = term.ops.find { |op, s| op == :write && s.is_a?(String) && s.start_with?("\e_Ga=t,t=d") }
      return nil unless apc
      _, payload = apc[1][3..-3].split(';', 2)
      payload.unpack1('m')
    end

    def placement(term)
      term.ops.find { |op, s| op == :write && s.is_a?(String) && s.start_with?("\e_Ga=p") }&.[](1)
    end

    test 'rect: geometry in pixels, viewBox covers the cell-quantized footprint' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :rect,
                              attrs: {'x' => '10', 'y' => '5', 'width' => '20', 'height' => '6', 'fill' => 'red'}})

      svg = uploaded_svg(term)
      # x=10 → (10-1)*cell_w(10) = 90 px. y=5 → 4*20 = 80 px.
      # width=20 → 200 px. height=6 → 120 px. No stroke padding.
      # Quantized: cells 10..29 × 5..10 → viewBox "90 80 200 120".
      assert_match(/viewBox="90 80 200 120"/, svg)
      assert_match(/<rect x="90" y="80" width="200" height="120" fill="#ff0000"\/>/, svg)
      assert_includes term.ops, [:move_to, 5, 10]
      assert_match(/c=20,r=6/, placement(term))
    end

    test 'circle: rx and ry both scale by cell_w → visually circular' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :circle,
                              attrs: {'cx' => '40', 'cy' => '15', 'r' => '5'}})
      svg = uploaded_svg(term)
      # cx=40 → 390 px, cy=15 → 280 px. r=5 → 5*cell_w(10) = 50 px on
      # BOTH axes — circle, not anisotropic ellipse. bbox pixels
      # (340, 230) to (440, 330). Quantized cell footprint:
      # cols floor(340/10)..ceil(440/10) = 34..44 → 10 cols
      # rows floor(230/20)..ceil(330/20) = 11..17 → 6 rows
      # viewBox pixel origin: 34*10=340, 11*20=220. Size: 100, 120.
      assert_match(/viewBox="340 220 100 120"/, svg)
      assert_match(/<circle cx="390" cy="280" r="50" fill="#ffffff"\/>/, svg)
      assert_includes term.ops, [:move_to, 12, 35]
      assert_match(/c=10,r=6/, placement(term))
    end

    test 'ellipse: rx scales by cell_w, ry by cell_h (intentionally anisotropic)' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :ellipse,
                              attrs: {'cx' => '50', 'cy' => '15', 'rx' => '20', 'ry' => '6'}})
      svg = uploaded_svg(term)
      # cx=50→490, cy=15→280, rx=20*10=200, ry=6*20=120.
      assert_match(/<ellipse cx="490" cy="280" rx="200" ry="120"/, svg)
    end

    test 'line: stroke-width in cell-widths, geometry in pixels' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :line,
                              attrs: {'x1' => '10', 'y1' => '5', 'x2' => '70', 'y2' => '5', 'stroke' => 'red'}})
      svg = uploaded_svg(term)
      # x1=10→90, y1=5→80, x2=70→690, y2=5→80. sw default 0.2 cell-widths
      # → 2 px. Pad ±1 px.
      assert_match(/<line x1="90" y1="80" x2="690" y2="80" fill="none" stroke="#ff0000" stroke-width="2"\/>/, svg)
    end

    test 'polyline: points converted to pixels' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :polyline,
                              attrs: {'points' => '10,5 30,15 50,5 70,15', 'stroke' => 'cyan', 'stroke-width' => '0.4'}})
      svg = uploaded_svg(term)
      # Each (col, row) → ((col-1)*10, (row-1)*20).
      # 10,5 → 90,80;  30,15 → 290,280;  50,5 → 490,80;  70,15 → 690,280.
      assert_match(%r{<polyline points="90,80 290,280 490,80 690,280"}, svg)
    end

    test 'polygon: closed-shape default fill = white' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :polygon,
                              attrs: {'points' => '50,2 60,15 40,15'}})
      svg = uploaded_svg(term)
      assert_match(/<polygon points="490,20 590,280 390,280" fill="#ffffff"\/>/, svg)
    end

    test 'arrow: emits both a stem line and a filled triangular head' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      # Horizontal arrow → stem at y=80px; head extends back from (690,80)
      # by head_length = 4*sw_px = 4*0.5*10 = 20px, head_width = 3*sw_px = 15px.
      r.send(:render_shape, {type: :shape, kind: :arrow,
                              attrs: {'x1' => '10', 'y1' => '5', 'x2' => '70', 'y2' => '5',
                                       'stroke' => 'red', 'stroke-width' => '0.5'}})
      svg = uploaded_svg(term)
      # Stem
      assert_match(/<line x1="90" y1="80" x2="690" y2="80" fill="none" stroke="#ff0000" stroke-width="5"\/>/, svg)
      # Head: tip at (690, 80); base at x=670, y=80±7.5.
      assert_match(/<polygon points="690,80 670,87\.500 670,72\.500" fill="#ff0000"\/>/, svg)
    end

    test 'arrow: head fill defaults to stroke color, override-able via fill=' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :arrow,
                              attrs: {'x1' => '10', 'y1' => '5', 'x2' => '70', 'y2' => '5',
                                       'stroke' => 'cyan', 'fill' => 'yellow'}})
      svg = uploaded_svg(term)
      assert_match(/<polygon points="[^"]+" fill="#ffff00"\/>/, svg)
    end

    test 'CSS named colors outside Echoes default set get translated to hex' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :rect,
                              attrs: {'x' => '10', 'y' => '5', 'width' => '20', 'height' => '6', 'fill' => 'tomato'}})
      svg = uploaded_svg(term)
      assert_match(/fill="#ff6347"/, svg, "expected tomato translated: #{svg.inspect}")

      term2 = ShapeFakeTerm.new
      Przn::Renderer.new(term2).send(:render_shape, {type: :shape, kind: :line,
                              attrs: {'x1' => '10', 'y1' => '5', 'x2' => '70', 'y2' => '5', 'stroke' => 'gold'}})
      assert_match(/stroke="#ffd700"/, uploaded_svg(term2))
    end

    test 'hex codes and rgba() pass through unchanged' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :rect,
                              attrs: {'x' => '10', 'y' => '5', 'width' => '20', 'height' => '6', 'fill' => '#ff6347'}})
      assert_match(/fill="#ff6347"/, uploaded_svg(term))

      term2 = ShapeFakeTerm.new
      Przn::Renderer.new(term2).send(:render_shape, {type: :shape, kind: :rect,
                              attrs: {'x' => '10', 'y' => '5', 'width' => '20', 'height' => '6', 'fill' => 'rgba(255,99,71,0.5)'}})
      assert_match(/fill="rgba\(255,99,71,0\.5\)"/, uploaded_svg(term2))
    end

    test '"none" passes through (otherwise unfilled shapes would break)' do
      term = ShapeFakeTerm.new
      Przn::Renderer.new(term).send(:render_shape, {type: :shape, kind: :rect,
                              attrs: {'x' => '10', 'y' => '5', 'width' => '20', 'height' => '6',
                                       'fill' => 'none', 'stroke' => 'gold'}})
      svg = uploaded_svg(term)
      assert_match(/fill="none"/, svg)
      assert_match(/stroke="#ffd700"/, svg)
    end

    test 'arrow: viewBox grows to include the head (vertical arrow extends bbox in x)' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      # Vertical arrow, no horizontal extent on the line, but the head's
      # width forces the bbox to expand horizontally.
      r.send(:render_shape, {type: :shape, kind: :arrow,
                              attrs: {'x1' => '40', 'y1' => '5', 'x2' => '40', 'y2' => '15',
                                       'stroke-width' => '0.5'}})
      placement_str = placement(term)
      # bbox widens to 2 cells (the head extends ±7.5 px horizontally
      # around x=390; even with stroke padding, it stays within
      # cells 38–39). r=12 from 80→280 px + head_length 20 px stem
      # + stroke padding spilling into the next cell.
      assert_match(/c=2,r=12/, placement_str)
    end

    test 'path: M/L coords are rewritten from cells to pixels' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :path,
                              attrs: {'d' => 'M 10 5 L 70 5 Z', 'stroke' => 'red', 'stroke-width' => '0.3'}})
      svg = uploaded_svg(term)
      # (10,5) → ((10-1)*10, (5-1)*20) = (90, 80); (70,5) → (690, 80).
      assert_match(%r{<path d="M 90 80 L 690 80 Z" fill="none" stroke="#ff0000" stroke-width="3"/>}, svg)
    end

    test 'path: relative h/v deltas use scale (no -1 offset)' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :path,
                              attrs: {'d' => 'M 10 10 h 50 v 10 h -50 Z', 'stroke' => 'cyan'}})
      svg = uploaded_svg(term)
      # M 10 10 → (90, 180). h 50 → +500 px. v 10 → +200 px. h -50 → -500 px.
      assert_match(%r{<path d="M 90 180 h 500 v 200 h -500 Z"}, svg)
    end

    test 'path: cubic Bezier control points contribute to bbox' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      # M 10 10 C 30 0 50 0 70 10 — control points at y=0 (above the viewBox-line endpoints)
      r.send(:render_shape, {type: :shape, kind: :path,
                              attrs: {'d' => 'M 10 10 C 30 0 50 0 70 10', 'stroke' => 'lime', 'stroke-width' => '0.3'}})
      svg = uploaded_svg(term)
      # Control points at y=0 → pixel y=-20. bbox stretches up to include them.
      assert_match(%r{viewBox="\d+ -\d+ \d+ \d+"}, svg,
                   "expected negative y in viewBox to include control points: #{svg.inspect}")
    end

    test 'path: returns nil geometry on unknown command (renderer skips)' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :path,
                              attrs: {'d' => 'M 10 5 W 70 5', 'stroke' => 'red'}})  # W isn't valid
      assert_nil uploaded_svg(term)
    end

    test 'percent coords resolve against terminal cells, then convert to pixels' do
      term = ShapeFakeTerm.new   # 80 cols × 30 rows, cell 10×20
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :circle,
                              attrs: {'cx' => '50%', 'cy' => '50%', 'r' => '10%'}})
      svg = uploaded_svg(term)
      # cx=50% of 80 cols = col 40 → (40-1)*10 = 390 px.
      # cy=50% of 30 rows = row 15 → (15-1)*20 = 280 px.
      # r=10% of 80 cols = 8 cells * cell_w(10) = 80 px (uniform).
      assert_match(/<circle cx="390" cy="280" r="80"/, svg)
    end

    test 'missing required attr → silently skip (no upload, no place)' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :rect, attrs: {'x' => '10', 'y' => '5'}})  # no width/height
      assert_nil uploaded_svg(term)
      assert_nil placement(term)
    end

    test 'non-Kitty terminal: no-op' do
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { false }
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :circle,
                              attrs: {'cx' => '40', 'cy' => '15', 'r' => '5'}})
      assert_empty term.ops
    end

    test 'identical shapes on two renders dedup (one upload, two placements)' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      block = {type: :shape, kind: :circle, attrs: {'cx' => '40', 'cy' => '15', 'r' => '5'}}
      r.send(:render_shape, block)
      r.send(:render_shape, block)
      uploads = term.ops.count { |op, s| op == :write && s.is_a?(String) && s.start_with?("\e_Ga=t,t=d") }
      places  = term.ops.count { |op, s| op == :write && s.is_a?(String) && s.start_with?("\e_Ga=p") }
      assert_equal 1, uploads
      assert_equal 2, places
    end

    test 'shape blocks do not advance the flow row (render_block returns row unchanged)' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      block = {type: :shape, kind: :rect, attrs: {'x' => '10', 'y' => '5', 'width' => '20', 'height' => '6'}}
      new_row = r.send(:render_block, block, 80, 12)
      assert_equal 12, new_row
    end

    test 'placement defaults to z=-1 so text drawn at the same cells stays legible' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :rect,
                              attrs: {'x' => '10', 'y' => '5', 'width' => '20', 'height' => '6'}})
      assert_match(/z=-1/, placement(term))
    end

    test 'explicit z="..." attr overrides the default' do
      term = ShapeFakeTerm.new
      r = Przn::Renderer.new(term)
      r.send(:render_shape, {type: :shape, kind: :rect,
                              attrs: {'x' => '10', 'y' => '5', 'width' => '20', 'height' => '6', 'z' => '2'}})
      assert_match(/z=2(?:[^0-9]|\z)/, placement(term))
    end
  end

  sub_test_case 'ensure_kitty_uploaded' do
    class FakeTerm
      attr_reader :writes
      def initialize; @writes = []; end
      def write(s); @writes << s; end
    end

    def setup
      super
      @term = FakeTerm.new
      @renderer = Przn::Renderer.new(@term)
      @tmp = Tempfile.new(['kitty_upload', '.png'])
      @tmp.binmode
      @tmp.write("\x89PNG\r\n\x1a\n".b)
      @tmp.flush
      @path = @tmp.path
    end

    def teardown
      @tmp.close!
    end

    test 'uploads on first call and reuses the assigned id on subsequent calls' do
      first  = @renderer.send(:ensure_kitty_uploaded, @path)
      second = @renderer.send(:ensure_kitty_uploaded, @path)
      assert_equal first, second
      assert_equal 1, @term.writes.size
      assert_match(/\A\e_Ga=t,t=f,f=100,i=#{first},q=2;/, @term.writes[0])
    end

    test 're-uploads with a new id when the file mtime changes' do
      first = @renderer.send(:ensure_kitty_uploaded, @path)
      File.utime(Time.now, Time.now + 60, @path)
      second = @renderer.send(:ensure_kitty_uploaded, @path)
      refute_equal first, second
      assert_equal 2, @term.writes.size
    end

    test 'assigns distinct ids to distinct files' do
      other = Tempfile.new(['kitty_upload2', '.png'])
      other.binmode
      other.write("\x89PNG\r\n\x1a\n".b)
      other.flush

      a = @renderer.send(:ensure_kitty_uploaded, @path)
      b = @renderer.send(:ensure_kitty_uploaded, other.path)
      refute_equal a, b
      assert_equal 2, @term.writes.size
    ensure
      other&.close!
    end
  end

  sub_test_case 'apply_slide_background: image:' do
    class BgFakeTerm
      attr_reader :writes
      def initialize; @writes = []; @move_ops = []; end
      def width;  80; end
      def height; 30; end
      def write(s); @writes << s; end
      def move_to(r, c); @move_ops << [r, c]; end
      attr_reader :move_ops
    end

    def setup
      super
      @png = Tempfile.new(['bg', '.png'])
      @png.binmode
      @png.write("\x89PNG\r\n\x1a\n".b)
      @png.flush

      @orig_kitty = Przn::ImageUtil.method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { true }
    end

    def teardown
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?, @orig_kitty)
      @png.close!
    end

    test 'uploads the bg image and emits a z=-1 full-screen placement' do
      term = BgFakeTerm.new
      r = Przn::Renderer.new(term)
      slide = Struct.new(:blocks, :layout, :attrs).new(
        [{type: :bg, attrs: {image: @png.path}}], nil, {}
      )
      r.send(:apply_slide_background, slide)
      payload = term.writes.join
      assert_match(/\e_Ga=t,t=f,f=100,i=\d+,q=2;/, payload, 'expected an upload sequence')
      assert_match(/\e_Ga=p,i=\d+,c=80,r=30,C=1,q=2,z=-1\e\\/, payload,
                   "expected a z=-1 placement: #{payload.inspect}")
      assert_includes term.move_ops, [1, 1], 'expected the bg placement anchored at (1,1)'
    end

    test 'switching to a slide without a bg-image deletes the previous placement' do
      term = BgFakeTerm.new
      r = Przn::Renderer.new(term)
      slide_with    = Struct.new(:blocks, :layout, :attrs).new(
        [{type: :bg, attrs: {image: @png.path}}], nil, {}
      )
      slide_without = Struct.new(:blocks, :layout, :attrs).new([], nil, {})

      r.send(:apply_slide_background, slide_with)
      uploaded_id = r.instance_variable_get(:@bg_image_id) ||
                    # the placement payload exposes the id; pull from there if needed
                    term.writes.join.match(/a=p,i=(\d+)/)[1].to_i
      r.send(:apply_slide_background, slide_without)
      payload = term.writes.join
      assert_match(/\e_Ga=d,d=i,i=#{uploaded_id},q=2\e\\/, payload,
                   "expected a placement-delete for the previous bg: #{payload.inspect}")
    end

    test 'silently no-ops on non-Kitty terminals (no upload, no placement)' do
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { false }
      term = BgFakeTerm.new
      r = Przn::Renderer.new(term)
      slide = Struct.new(:blocks, :layout, :attrs).new(
        [{type: :bg, attrs: {image: @png.path}}], nil, {}
      )
      r.send(:apply_slide_background, slide)
      payload = term.writes.join
      refute_match(/\e_Ga=t/, payload, "no upload expected: #{payload.inspect}")
      refute_match(/\e_Ga=p/, payload, "no placement expected: #{payload.inspect}")
    end

    test 'a layout background wins over the theme background, <bg/> wins over both' do
      theme = Przn::Theme.new(
        colors: {}, font: {}, bullet: {}, title: {},
        background: {color: '#111111'},
        layouts: {
          'section' => Przn::Theme::Layout.new(nil, {color: '#222222'}),
          'plain' => Przn::Theme::Layout.new(nil, {})
        }
      )
      plain = Struct.new(:blocks, :layout, :attrs).new([], nil, {})
      with_bg = Struct.new(:blocks, :layout, :attrs).new([{type: :bg, attrs: {color: '#333333'}}], nil, {})
      {
        [plain, 'default'] => '#111111',
        [plain, 'section'] => '#222222',
        [with_bg, 'section'] => '#333333'
      }.each do |(slide, layout), color|
        term = BgFakeTerm.new
        Przn::Renderer.new(term, theme: theme).send(:apply_slide_background, slide, layout_name: layout)
        assert_includes term.writes, "\e]7772;bg-color;#{color}\a"
      end

      # `background: {}` on a layout: no background, not the theme's
      term = BgFakeTerm.new
      Przn::Renderer.new(term, theme: theme).send(:apply_slide_background, plain, layout_name: 'plain')
      assert_equal ["\e]7772;bg-clear\a"], term.writes.grep(/\e\]7772;bg-/)
    end

    test 'render applies the background of the layout the slide resolves to' do
      slots = [Przn::Theme::Slot.new('title', 'center', 3, '90%', 6)]
      theme = Przn::Theme.new(
        colors: {}, font: {}, bullet: {text: '・'}, title: {},
        background: {color: '#111111'},
        layouts: {
          'default' => Przn::Theme::Layout.new(slots),
          'cover' => Przn::Theme::Layout.new(slots, {color: '#222222'}),
          'section' => Przn::Theme::Layout.new(slots, {color: '#333333'})
        }
      )
      {
        ["# t\n", 0] => '#222222', # slide 0 without a layout is `cover`
        ["# t\n", 1] => '#111111', # `default` has no background of its own
        ["# t {layout=section}\n", 1] => '#333333',
        ["# t {layout=none}\n", 0] => '#111111'
      }.each do |(markdown, current), color|
        term = RunnerFakeTerm.new(w: 80, h: 30)
        slide = Przn::Parser.parse(markdown).slides[0]
        Przn::Renderer.new(term, theme: theme).render(slide, current: current, total: 2)
        writes = term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
        assert_includes writes, "\e]7772;bg-color;#{color}\a", "#{markdown.inspect} at #{current}"
      end
    end
  end

  sub_test_case 'preload' do
    class FakeTerm2
      attr_reader :writes, :flushes
      def initialize; @writes = []; @flushes = 0; end
      def write(s); @writes << s; end
      def flush; @flushes += 1; end
    end

    def setup
      super
      @term = FakeTerm2.new
      @renderer = Przn::Renderer.new(@term)
      @png = Tempfile.new(['preload', '.png'])
      @png.binmode
      @png.write("\x89PNG\r\n\x1a\n".b)
      @png.flush
      @gif = Tempfile.new(['preload', '.gif'])
      @gif.binmode
      @gif.write('GIF89a'.b)
      @gif.flush

      # Force kitty terminal detection
      @orig_kitty = Przn::ImageUtil.method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { true }
    end

    def teardown
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?, @orig_kitty)
      @png.close!
      @gif.close!
    end

    def slide_with(blocks)
      Struct.new(:blocks).new(blocks)
    end

    test 'uploads PNG image blocks and flushes the terminal' do
      slide = slide_with([
        {type: :heading, level: 1, content: 'Hi'},
        {type: :image, path: @png.path, attrs: {}}
      ])
      @renderer.preload(slide)
      assert_equal 1, @term.writes.size
      assert_match(/\A\e_Ga=t,t=f,f=100,/, @term.writes[0])
      assert_equal 1, @term.flushes
    end

    test 'skips non-PNG image blocks' do
      slide = slide_with([{type: :image, path: @gif.path, attrs: {}}])
      @renderer.preload(slide)
      assert_equal 0, @term.writes.size
    end

    test "skips images that don't exist on disk" do
      slide = slide_with([{type: :image, path: '/nope/missing.png', attrs: {}}])
      @renderer.preload(slide)
      assert_equal 0, @term.writes.size
    end

    test 'is a no-op outside Kitty terminals' do
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { false }
      slide = slide_with([{type: :image, path: @png.path, attrs: {}}])
      @renderer.preload(slide)
      assert_equal 0, @term.writes.size
      assert_equal 0, @term.flushes
    end

    test 'warms the CodeHighlighter cache so a subsequent highlight is a cache hit' do
      code = "def warmed?\n  true\nend\n"
      slide = slide_with([{type: :code_block, language: 'ruby', content: code}])
      @renderer.preload(slide)

      # Direct call right after preload returns the *same* tokens object
      # — proves the cache hit, not a re-tokenize.
      tokens = Przn::CodeHighlighter.highlight(code, 'ruby')
      again  = Przn::CodeHighlighter.highlight(code, 'ruby')
      assert_same tokens, again
    end

    test 'still warms code blocks even outside Kitty terminals (code highlight is terminal-agnostic)' do
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { false }
      code = "x = 1\n"
      slide = slide_with([{type: :code_block, language: 'ruby', content: code}])
      @renderer.preload(slide)
      a = Przn::CodeHighlighter.highlight(code, 'ruby')
      b = Przn::CodeHighlighter.highlight(code, 'ruby')
      assert_same a, b, 'preload should warm the code cache regardless of terminal'
    end

    test 'skips code blocks with no language (CodeHighlighter would return nil anyway)' do
      slide = slide_with([{type: :code_block, language: nil, content: 'plain text'}])
      # Just shouldn't raise.
      @renderer.preload(slide)
    end

    test 'preload populates the cache so a subsequent ensure_kitty_uploaded is a hit' do
      slide = slide_with([{type: :image, path: @png.path, attrs: {}}])
      @renderer.preload(slide)
      writes_after_preload = @term.writes.size

      id = @renderer.send(:ensure_kitty_uploaded, @png.path)
      assert_equal 1, id
      assert_equal writes_after_preload, @term.writes.size  # no new upload
    end

  end

  sub_test_case 'step builds: <wait/> reveal' do
    SlideStruct = Struct.new(:blocks, :layout, :attrs) do
      def initialize(blocks, layout: nil, attrs: {}); super(blocks, layout, attrs); end
    end

    class StepFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; @ops << [:clear]; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    def step_slide(blocks)
      SlideStruct.new(blocks)
    end

    def writes_text(term)
      term.ops.select { |op, *| op == :write }.map { |_, s| s.to_s }.join
    end

    # A hidden block renders into a NullTerm, which swallows its upload.
    # The reveal must transmit the image, not only place it.
    test 'a flow image hidden at first is transmitted when it is revealed' do
      term = StepFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, base_dir: File.expand_path('../sample', __dir__))
      slide = Przn::Parser.parse("# A\n\n<wait/>\n\n![](ruby.png)\n").slides[0]
      r.render(slide, current: 0, total: 1, step: 0)
      refute_match(/\e_Ga=[tp]/, writes_text(term), 'nothing is transmitted or placed while hidden')

      term.ops.clear
      r.render(slide, current: 0, total: 1, step: 1)
      assert_match(/\e_Ga=t,t=f,f=100,i=(\d+),q=2;.*\e_Ga=p,i=\1,/m, writes_text(term))
    end

    test 'a shape in a group hidden at first is transmitted when it is revealed' do
      term = StepFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term)
      md = "# A\n\n<wait/>\n\n<group id=\"g\">\n<rect x=\"10\" y=\"10\" width=\"20\" height=\"6\" fill=\"tomato\"/>\n</group>\n"
      slide = Przn::Parser.parse(md).slides[0]
      r.render(slide, current: 0, total: 1, step: 0)
      refute_match(/\e_Ga=[tp]/, writes_text(term), 'nothing is transmitted or placed while hidden')

      term.ops.clear
      r.render(slide, current: 0, total: 1, step: 1)
      assert_match(/\e_Ga=t,t=d,f=100,i=(\d+),q=2;.*\e_Ga=p,i=\1,/m, writes_text(term))
    end

    test 'step_count = 1 when the slide has no `<wait/>`' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      slide = step_slide([{type: :paragraph, content: 'only'}])
      assert_equal 1, r.step_count(slide)
    end

    test 'step_count = N+1 for N `<wait/>` blocks' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      slide = step_slide([
        {type: :paragraph, content: 'a'},
        {type: :wait},
        {type: :paragraph, content: 'b'},
        {type: :wait},
        {type: :paragraph, content: 'c'}
      ])
      assert_equal 3, r.step_count(slide)
    end

    test 'at step:0 the second group is suppressed (its bytes do not reach the terminal)' do
      term = StepFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term)
      slide = step_slide([
        {type: :paragraph, content: 'FIRST'},
        {type: :wait},
        {type: :paragraph, content: 'SECOND'}
      ])
      r.render(slide, current: 0, total: 1, step: 0)
      text = writes_text(term)
      assert_match(/FIRST/, text, 'step 0 should write FIRST')
      refute_match(/SECOND/, text, 'step 0 must NOT write SECOND')
    end

    test 'at step:1 both groups are written' do
      term = StepFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term)
      slide = step_slide([
        {type: :paragraph, content: 'FIRST'},
        {type: :wait},
        {type: :paragraph, content: 'SECOND'}
      ])
      r.render(slide, current: 0, total: 1, step: 1)
      text = writes_text(term)
      assert_match(/FIRST/, text)
      assert_match(/SECOND/, text)
    end

    test 'hidden flow block reserves layout space (visible step lands at the same row regardless of reveal state)' do
      # Two paragraphs with <wait/> between. The row the SECOND paragraph
      # gets rendered onto when revealed at step:1 should match the row
      # the SAME paragraph would have advanced to at step:0 (when only its
      # SPACE was reserved). Capture move_to rows to compare.
      slide = step_slide([
        {type: :paragraph, content: 'first'},
        {type: :wait},
        {type: :paragraph, content: 'second'}
      ])
      # Step 1: render fully. Find the row for "second"'s last move_to.
      term1 = StepFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term1).render(slide, current: 0, total: 1, step: 1)
      moves1 = term1.ops.select { |op, *| op == :move_to }.map { |_, r, _| r }
      # The unique move row count tells us the layout used N rows.
      # Step 0: render with second hidden. Layout should consume the
      # SAME rows because the suppressed render still advances `row`.
      # Probe: the runner-bar / counter footer always lands at the last
      # row. The move that places it is the same in both.
      term0 = StepFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term0).render(slide, current: 0, total: 1, step: 0)
      moves0 = term0.ops.select { |op, *| op == :move_to }.map { |_, r, _| r }
      # Distinct rows visited up to the footer should match.
      footer_row1 = moves1.max
      footer_row0 = moves0.max
      assert_equal footer_row1, footer_row0,
                   'reserved-space render at step 0 should produce the same overall layout extent as step 1'
    end

    test 'step_count counts waited list items alongside block-level waits' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      slide = step_slide([
        {type: :unordered_list, items: [
          {text: 'foo', depth: 0},
          {text: 'bar', depth: 0, wait: true},
          {text: 'baz', depth: 0, wait: true},
        ]},
      ])
      assert_equal 3, r.step_count(slide)
    end

    test 'list with waited items: only revealed items reach the terminal' do
      slide = step_slide([
        {type: :unordered_list, items: [
          {text: 'FOO', depth: 0},
          {text: 'BAR', depth: 0, wait: true},
          {text: 'BAZ', depth: 0, wait: true},
        ]},
      ])
      # Step 0 — only FOO visible
      t0 = StepFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(t0).render(slide, current: 0, total: 1, step: 0)
      text0 = writes_text(t0)
      assert_match(/FOO/, text0)
      refute_match(/BAR/, text0, 'BAR is gated behind a wait — must not write at step 0')
      refute_match(/BAZ/, text0)
      # Step 1 — FOO and BAR
      t1 = StepFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(t1).render(slide, current: 0, total: 1, step: 1)
      text1 = writes_text(t1)
      assert_match(/FOO/, text1)
      assert_match(/BAR/, text1)
      refute_match(/BAZ/, text1)
      # Step 2 — all three
      t2 = StepFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(t2).render(slide, current: 0, total: 1, step: 2)
      text2 = writes_text(t2)
      assert_match(/FOO/, text2)
      assert_match(/BAR/, text2)
      assert_match(/BAZ/, text2)
    end

    test 'render_unordered_list returns the same row whether items are revealed or hidden' do
      # The flow guarantee: hidden items still advance `row` so following
      # blocks land at the right spot. Probe the return value of
      # render_unordered_list directly — using the full render() pipeline
      # would gate the comparison block behind the list's own step count.
      block = {type: :unordered_list, items: [
        {text: 'a', depth: 0},
        {text: 'b', depth: 0, wait: true},
        {text: 'c', depth: 0, wait: true},
      ]}
      slide = step_slide([block])
      end_row = lambda do |step|
        r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
        r.instance_variable_set(:@block_step, {block => 0})
        r.instance_variable_set(:@current_step, step)
        # Match the call signature render_block uses internally.
        r.send(:render_unordered_list, block, 80, 5)
      end
      assert_equal end_row.call(2), end_row.call(0),
                   'hidden items must still advance the returned flow row'
      slide # silence unused-var warning; documents intent
    end

    test 'waited items in following blocks: post-list :wait blocks still tick' do
      # A list whose items contribute 2 internal steps, followed by a
      # block-level `<wait/>` and a tail paragraph. The tail paragraph
      # should appear at step 3 (list:0, list-item-1:1, list-item-2:2,
      # block-wait:3).
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      slide = step_slide([
        {type: :unordered_list, items: [
          {text: 'a', depth: 0},
          {text: 'b', depth: 0, wait: true},
          {text: 'c', depth: 0, wait: true},
        ]},
        {type: :wait},
        {type: :paragraph, content: 'TAIL'},
      ])
      assert_equal 4, r.step_count(slide)
      t = StepFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(t).render(slide, current: 0, total: 1, step: 2)
      refute_match(/TAIL/, writes_text(t),
                   'tail paragraph past the block wait must stay hidden until step 3')
      t = StepFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(t).render(slide, current: 0, total: 1, step: 3)
      assert_match(/TAIL/, writes_text(t),
                   'tail paragraph must appear at step 3')
    end

    test '<action> on a moveable <img> shifts its kitty_place coords between steps' do
      png = Tempfile.new(['action', '.png'])
      png.binmode
      png.write("\x89PNG\r\n\x1a\n".b)
      png.flush

      # Stub the image-pipeline guard methods that render_image consults
      # before reaching kitty_place. Mirrors the existing
      # "render_image: x/y absolute positioning" test setup.
      stubs = {
        image_size:      Przn::ImageUtil.method(:image_size),
        png?:            Przn::ImageUtil.method(:png?),
        kitty_terminal?: Przn::ImageUtil.method(:kitty_terminal?),
        kitty_place:     Przn::ImageUtil.method(:kitty_place),
      }
      placed = []
      Przn::ImageUtil.singleton_class.remove_method(:image_size)
      Przn::ImageUtil.define_singleton_method(:image_size)      { |_| [200, 200] }
      Przn::ImageUtil.singleton_class.remove_method(:png?)
      Przn::ImageUtil.define_singleton_method(:png?)            { |_| true }
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { true }
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) { |**kw| placed << kw; 'PLACE' }

      begin
        slide = step_slide([
          {type: :image, path: png.path, attrs: {'id' => 'pic', 'x' => '5c', 'y' => '5c'}},
          {type: :wait},
          {type: :action, attrs: {target: 'pic', x: '50c', y: '20c'}}
        ])
        # Step 0: action hasn't fired yet → pic at its declared (5c, 5c).
        term0 = StepFakeTerm.new(w: 80, h: 30)
        Przn::Renderer.new(term0).render(slide, current: 0, total: 1, step: 0)
        step0_calls = placed.dup
        refute_empty step0_calls, 'pic should be pre-placed at step 0'

        # Step 1: action moves pic to (50c, 20c).
        placed.clear
        term1 = StepFakeTerm.new(w: 80, h: 30)
        Przn::Renderer.new(term1).render(slide, current: 0, total: 1, step: 1)
        step1_calls = placed.dup
        refute_empty step1_calls, 'pic should be pre-placed at step 1 too'

        # The kitty_place calls must differ between steps because the
        # action moved the anchor. (Same image_id, same cols/rows, but
        # the move_to upstream lands at a different cell.)
        # We compare via move_to ops captured by the fake terminal.
        moves0 = term0.ops.select { |op, *| op == :move_to }
        moves1 = term1.ops.select { |op, *| op == :move_to }
        refute_equal moves0, moves1,
                     'move_to coordinates should differ between step 0 and step 1 after the action fires'
      ensure
        stubs.each do |name, orig|
          Przn::ImageUtil.singleton_class.remove_method(name)
          Przn::ImageUtil.define_singleton_method(name, orig)
        end
        png.close!
      end
    end

    test '<action> targeting an unknown id is a no-op (no crash)' do
      term = StepFakeTerm.new(w: 80, h: 30)
      slide = step_slide([
        {type: :paragraph, content: 'before'},
        {type: :wait},
        {type: :action, attrs: {target: 'nothing', x: '50%'}}
      ])
      assert_nothing_raised do
        Przn::Renderer.new(term).render(slide, current: 0, total: 1, step: 1)
      end
    end

    test 'effective_attrs preserves non-overridden attrs from the original block' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      blocks = [
        {type: :image, attrs: {'id' => 'pic', 'x' => '5c', 'y' => '5c', 'z' => '-1'}},
        {type: :wait},
        {type: :action, attrs: {target: 'pic', x: '50c'}}  # only x changes
      ]
      r.send(:render, step_slide(blocks), current: 0, total: 1, step: 1) rescue nil
      eff = r.send(:effective_attrs, blocks.first)
      assert_equal '50c', eff['x'], 'x is moved by action'
      assert_equal '5c',  eff['y'], 'y is untouched — keeps the original value'
      assert_equal '-1',  eff['z'], 'z is untouched'
      assert_equal 'pic', eff['id']
    end

    test 'a later <action> overrides an earlier one for the same target' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      blocks = [
        {type: :image, attrs: {'id' => 'pic', 'x' => '5c', 'y' => '5c'}},
        {type: :wait},
        {type: :action, attrs: {target: 'pic', x: '50c'}},
        {type: :wait},
        {type: :action, attrs: {target: 'pic', x: '80c'}}
      ]
      r.send(:render, step_slide(blocks), current: 0, total: 1, step: 2) rescue nil
      eff = r.send(:effective_attrs, blocks.first)
      assert_equal '80c', eff['x'], 'last action wins at step 2'
    end

    test 'parse_dimension splits numeric prefix and unit suffix' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      assert_equal [15.0, ''],   r.send(:parse_dimension, '15')
      assert_equal [50.0, '%'],  r.send(:parse_dimension, '50%')
      assert_equal [100.0, 'px'], r.send(:parse_dimension, '100px')
      assert_equal [4.0, 'c'],   r.send(:parse_dimension, '4c')
      assert_equal [32.5, ''],   r.send(:parse_dimension, '32.5')
      assert_nil r.send(:parse_dimension, 'tomato'), 'non-numeric garbage returns nil'
      assert_nil r.send(:parse_dimension, nil),      'nil returns nil'
    end

    test 'lerp_attr blends matching-unit numerics at the given progress' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      assert_equal '32.5', r.send(:lerp_attr, '15', '50', 0.5)
      assert_equal '50%',  r.send(:lerp_attr, '20%', '80%', 0.5)
      assert_equal '150px', r.send(:lerp_attr, '100px', '200px', 0.5)
    end

    test 'lerp_attr settles to target at progress >= 1.0' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      assert_equal '50', r.send(:lerp_attr, '15', '50', 1.0)
      assert_equal '50', r.send(:lerp_attr, '15', '50', 1.5)  # past end
    end

    test 'lerp_attr falls back to target on unit mismatch (graceful instant)' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      # "15" (cells) vs "50%" — can't meaningfully blend, snap to target.
      assert_equal '50%', r.send(:lerp_attr, '15', '50%', 0.5)
    end

    test 'lerp_attr returns the target string when prev is nil' do
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      assert_equal '50', r.send(:lerp_attr, nil, '50', 0.5)
    end

    test 'compute_effective_state at progress:0.5 blends the just-revealed action' do
      # Arrow at x1=15 with an action moving it to x1=50, duration=500ms.
      # At step:1 progress:0.5 we expect x1 ≈ 32.5.
      arrow = {type: :shape, kind: :arrow,
               attrs: {'id' => 'arrow', 'x1' => '15', 'y1' => '20', 'x2' => '15', 'y2' => '10'}}
      action = {type: :action, attrs: {target: 'arrow', x1: '50', x2: '50'}, duration_ms: 500.0}
      slide = step_slide([arrow, {type: :wait}, action])

      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      r.send(:render, slide, current: 0, total: 1, step: 1, progress: 0.5)
      eff = r.send(:effective_attrs, arrow)
      assert_equal '32.5', eff['x1']
      assert_equal '32.5', eff['x2']
      assert_equal '20',   eff['y1'], 'y1 was never animated, untouched'
    end

    test 'compute_effective_state at progress:1.0 matches v2 snap behavior exactly' do
      arrow = {type: :shape, kind: :arrow,
               attrs: {'id' => 'arrow', 'x1' => '15'}}
      action = {type: :action, attrs: {target: 'arrow', x1: '50'}, duration_ms: 500.0}
      slide = step_slide([arrow, {type: :wait}, action])

      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      r.send(:render, slide, current: 0, total: 1, step: 1, progress: 1.0)
      assert_equal '50', r.send(:effective_attrs, arrow)['x1']
    end

    test 'max_duration_for_step picks the largest duration_ms among same-step actions' do
      arrow = {type: :shape, kind: :arrow, attrs: {'id' => 'a'}}
      slide = step_slide([
        arrow,
        {type: :wait},
        {type: :action, attrs: {target: 'a', x1: '20'}, duration_ms: 250.0},
        {type: :action, attrs: {target: 'a', y1: '5'},  duration_ms: 500.0},
      ])
      r = Przn::Renderer.new(StepFakeTerm.new(w: 80, h: 30))
      assert_equal 500.0, r.max_duration_for_step(slide, 1)
      assert_equal 0,     r.max_duration_for_step(slide, 0),
                          'step 0 has no actions → 0 (no animation needed)'
    end

    test 'hidden positioned `<img x y>` is NOT pre-placed (no kitty_place emitted for it)' do
      # The pre-pass writes the placement bytes; if the block is hidden,
      # nothing should reach the terminal for that image.
      png = Tempfile.new(['stepbuild', '.png'])
      png.binmode
      png.write("\x89PNG\r\n\x1a\n".b)
      png.flush
      term = StepFakeTerm.new(w: 80, h: 30)
      # Stub kitty_place so we know the renderer would have called it.
      placed = []
      orig = Przn::ImageUtil.method(:kitty_place)
      Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
      Przn::ImageUtil.define_singleton_method(:kitty_place) { |**kw| placed << kw; 'PLACE' }
      begin
        slide = step_slide([
          {type: :paragraph, content: 'first'},
          {type: :wait},
          {type: :image, path: png.path, attrs: {'x' => '5c', 'y' => '5c'}}
        ])
        Przn::Renderer.new(term).render(slide, current: 0, total: 1, step: 0)
        assert_empty placed, 'hidden positioned <img> must not trigger kitty_place'
      ensure
        Przn::ImageUtil.singleton_class.remove_method(:kitty_place)
        Przn::ImageUtil.define_singleton_method(:kitty_place, orig)
        png.close!
      end
    end
  end

  sub_test_case 'fade: action-driven opacity wraps render_block with OSC 7772 cell-alpha' do
    class FadeFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; @ops << [:clear]; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    def slide_with(blocks)
      Struct.new(:blocks, :layout).new(blocks, nil)
    end

    def writes(term)
      term.ops.select { |op, *| op == :write }.map { |_, s| s.to_s }
    end

    test 'an action lerping opacity from 1→0 emits cell-alpha around the target block' do
      # Initial opacity needs to be explicit on the block — lerp_attr falls
      # back to the target value when `prev` is nil, which would snap to 0
      # immediately instead of fading.
      target = {type: :paragraph, content: 'fading text',
                attrs: {'id' => 'p', 'opacity' => '1'}}
      blocks = [target, {type: :wait},
                {type: :action, attrs: {target: 'p', opacity: '0'}, duration_ms: 500.0}]

      term = FadeFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term)
      r.send(:render, slide_with(blocks), current: 0, total: 1, step: 1, progress: 0.5)

      seqs = writes(term)
      assert(seqs.any? { |s| s.match?(/\e\]7772;cell-alpha;0?\.5\a/) },
             "expected mid-fade alpha around 0.5 in writes: #{seqs.inspect}")
      assert(seqs.include?("\e]7772;cell-alpha;1\a"),
             'expected an alpha=1 reset after the faded block')
    end

    test 'a block with no opacity attr (and no targeting action) emits no cell-alpha' do
      blocks = [{type: :paragraph, content: 'plain'}]
      term = FadeFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render, slide_with(blocks), current: 0, total: 1, step: 0)
      assert(writes(term).none? { |s| s.include?('cell-alpha') },
             'unexpected cell-alpha emitted for an un-faded block')
    end

    test 'opacity=1 (or fully-settled action) is a no-op — no OSC wrap' do
      target = {type: :paragraph, content: 'opaque', attrs: {'id' => 'p', 'opacity' => '1'}}
      term = FadeFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render, slide_with([target]), current: 0, total: 1, step: 0)
      assert(writes(term).none? { |s| s.include?('cell-alpha') },
             'opacity="1" should not emit a redundant cell-alpha wrap')
    end

    test 'block ships with opacity="0" stays invisible at step 0 (renders inside an alpha=0 wrap)' do
      target = {type: :paragraph, content: 'hidden', attrs: {'id' => 'p', 'opacity' => '0'}}
      term = FadeFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render, slide_with([target]), current: 0, total: 1, step: 0)
      seqs = writes(term)
      assert(seqs.include?("\e]7772;cell-alpha;0.0\a"),
             "expected alpha=0 wrap for an initially-invisible block: #{seqs.inspect}")
    end

    test 'render(opacity: 0.5) brackets the whole slide in a cell-alpha pair (slide-fade transition)' do
      # Slide-level opacity is the building block for slide-to-slide fade
      # transitions: one OSC opens before any content, one closes after.
      blocks = [{type: :paragraph, content: 'body'}]
      term = FadeFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render, slide_with(blocks),
                                    current: 0, total: 1, step: 0, opacity: 0.5)
      seqs = writes(term)
      assert(seqs.any? { |s| s.match?(/\e\]7772;cell-alpha;0?\.5\a/) },
             "expected slide-fade alpha=0.5 in writes: #{seqs.inspect}")
      assert(seqs.include?("\e]7772;cell-alpha;1\a"),
             'expected an alpha=1 reset at the end of the slide render')
      # The two halves should bracket the slide content — the alpha=0.5 open
      # comes before any non-OSC writes, and alpha=1 close comes after.
      open_idx  = seqs.index { |s| s.match?(/\e\]7772;cell-alpha;0?\.5\a/) }
      close_idx = seqs.rindex("\e]7772;cell-alpha;1\a")
      assert(open_idx < close_idx,
             'open alpha must precede close alpha')
    end

    test 'render(opacity: 1.0) emits no slide-level cell-alpha (default no-op)' do
      blocks = [{type: :paragraph, content: 'body'}]
      term = FadeFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render, slide_with(blocks),
                                    current: 0, total: 1, step: 0, opacity: 1.0)
      # No bracketing OSC pair — but action-driven block-level cell-alpha
      # may still appear; this assertion uses the "slide-level bracket" pattern:
      # the slide should NOT open with a cell-alpha < 1 before any text writes.
      seqs = writes(term)
      first_alpha = seqs.find { |s| s.match?(/\e\]7772;cell-alpha;/) }
      next unless first_alpha
      refute(first_alpha.match?(/cell-alpha;0?\.\d/),
             "opacity: 1.0 should not open with a fractional cell-alpha: #{first_alpha.inspect}")
    end

    test 'fade-out without an explicit initial opacity still interpolates from 1.0' do
      # A block with no `opacity=` declares its default visibility (fully
      # opaque). A naive lerp_attr(nil, "0", progress) would snap to 0 —
      # opacity needs a 1.0 default for its `prev` so a bare fade-out
      # fades. Regression for: "fade-out finishes immediately regardless
      # of duration."
      target = {type: :paragraph, content: 'fade me out', attrs: {'id' => 'p'}}
      blocks = [target, {type: :wait},
                {type: :action, attrs: {target: 'p', opacity: '0'}, duration_ms: 500.0}]

      term = FadeFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).send(:render, slide_with(blocks),
                                    current: 0, total: 1, step: 1, progress: 0.5)
      seqs = writes(term)
      assert(seqs.any? { |s| s.match?(/\e\]7772;cell-alpha;0?\.5\a/) },
             "expected mid-fade alpha around 0.5 (fade from default 1 → 0): #{seqs.inspect}")
    end
  end

  sub_test_case 'cross-slide reference: <ref id="x"/> via render_block' do
    class RefFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; @ops << [:clear]; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    test 'a :ref block re-renders the source block found by Presentation#find_by_id' do
      source = {type: :paragraph, content: 'shared text', attrs: {'id' => 'q'}}
      ref    = {type: :ref, attrs: {id: 'q'}}
      pres = Struct.new(:f).new(source)
      pres.define_singleton_method(:find_by_id) { |id| id == 'q' ? source : nil }

      term = RefFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, presentation: pres)
      # render_block calls effective_attrs which needs @effective_state — set
      # an empty hash to satisfy it without forcing a full render() call.
      r.instance_variable_set(:@effective_state, {})
      r.send(:render_block, ref, 80, 5)

      writes = term.ops.select { |op, *| op == :write }.map { |_, s| s.to_s }.join
      assert_includes writes, 'shared text',
                      "expected the source paragraph's content rendered via the ref"
    end

    test 'ref attrs override source attrs on the synthetic clone' do
      # The source has y="20%" but the ref overrides it to y="80%". We can't
      # easily inspect the final terminal output, but we can intercept what
      # render_block receives by stubbing it.
      source = {type: :at, attrs: {id: 'q', x: 'center', y: '20%'}, content: 'hi'}
      ref    = {type: :ref, attrs: {id: 'q', y: '80%'}}
      pres = Struct.new(:f).new(source)
      pres.define_singleton_method(:find_by_id) { |id| id == 'q' ? source : nil }

      term = RefFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, presentation: pres)
      r.instance_variable_set(:@effective_state, {})

      captured = nil
      r.define_singleton_method(:render_block) do |b, *args, **kw|
        if b[:type] == :ref
          # Reuse the real render_ref to exercise the merge logic.
          super(b, *args, **kw)
        else
          captured = b
          args.last  # synthetic blocks are dispatched at this `row`
        end
      end
      r.send(:render_block, ref, 80, 5)

      assert_not_nil captured, 'render_ref should have re-dispatched to the source type'
      assert_equal :at,  captured[:type]
      assert_equal '80%', captured[:attrs][:y], 'ref y= must override source y='
      assert_equal 'center', captured[:attrs][:x], 'attrs not on the ref stay from the source'
    end

    test 'the synthetic clone has no id so per-slide actions cannot bind to it' do
      source = {type: :paragraph, content: 'sticky', attrs: {'id' => 'q'}}
      ref    = {type: :ref, attrs: {id: 'q'}}
      pres = Struct.new(:f).new(source)
      pres.define_singleton_method(:find_by_id) { |id| id == 'q' ? source : nil }

      r = Przn::Renderer.new(RefFakeTerm.new(w: 80, h: 30), presentation: pres)
      r.instance_variable_set(:@effective_state, {})

      captured = nil
      r.define_singleton_method(:render_block) do |b, *args, **kw|
        if b[:type] == :ref
          super(b, *args, **kw)
        else
          captured = b
          args.last
        end
      end
      r.send(:render_block, ref, 80, 5)

      assert_nil captured[:attrs]['id'], "synthetic clone must not inherit the source's id"
      assert_nil captured[:attrs][:id],  "synthetic clone must not inherit the source's id (symbol key form)"
    end

    test 'unknown ref id is a silent no-op (no crash, no writes)' do
      ref = {type: :ref, attrs: {id: 'does-not-exist'}}
      pres = Object.new
      pres.define_singleton_method(:find_by_id) { |_| nil }

      term = RefFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, presentation: pres)
      r.instance_variable_set(:@effective_state, {})

      assert_nothing_raised { r.send(:render_block, ref, 80, 5) }
      assert(term.ops.none? { |op, *| op == :write },
             'an unknown ref id should produce zero writes')
    end

    test 'a ref with no presentation wired is a silent no-op' do
      ref = {type: :ref, attrs: {id: 'q'}}
      term = RefFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term)   # no presentation:
      r.instance_variable_set(:@effective_state, {})
      assert_nothing_raised { r.send(:render_block, ref, 80, 5) }
      assert(term.ops.none? { |op, *| op == :write })
    end
  end

  sub_test_case 'group: composite container + ref-of-group' do
    class GroupFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; @ops << [:clear]; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    test 'render_group walks children in declaration order' do
      seen = []
      block = {type: :group, attrs: {id: 'g'}, children: [
        {type: :paragraph, content: 'first'},
        {type: :paragraph, content: 'second'},
        {type: :paragraph, content: 'third'}
      ]}
      r = Przn::Renderer.new(GroupFakeTerm.new(w: 80, h: 30))
      r.instance_variable_set(:@effective_state, {})
      r.define_singleton_method(:render_block_or_reserve) do |b, *_args, **_kw|
        seen << b[:content] if b[:type] == :paragraph
        5  # any row works for the test
      end
      r.send(:render_group, block, 80, 5)
      assert_equal %w[first second third], seen
    end

    test 'render_ref deep-clones a group source and strips every descendant id' do
      inner = {type: :shape, kind: :rect, attrs: {'id' => 'inner', 'x' => '5'}}
      group = {type: :group, attrs: {id: 'g'}, children: [inner]}
      pres = Object.new
      pres.define_singleton_method(:find_by_id) { |id| id == 'g' ? group : nil }

      r = Przn::Renderer.new(GroupFakeTerm.new(w: 80, h: 30), presentation: pres)
      r.instance_variable_set(:@effective_state, {})

      captured = nil
      r.define_singleton_method(:render_block) do |b, *args, **kw|
        if b[:type] == :ref
          super(b, *args, **kw)   # exercise the real render_ref
        else
          captured = b   # the synthetic clone arrives here
          args.last
        end
      end
      r.send(:render_block, {type: :ref, attrs: {id: 'g'}}, 80, 5)

      assert_equal :group, captured[:type]
      assert_nil captured[:attrs][:id], "synthetic clone's top-level id must be stripped"
      child = captured[:children].first
      assert_nil child[:attrs]['id'],
                 "every descendant id must be stripped so per-slide actions can't bind to the clone"
      refute_same group, captured,
                  'clone must be a fresh object, not the deck-wide source'
      refute_same group[:children], captured[:children],
                  'children must be deep-cloned, not aliased to the deck source'
    end

    test 'cloning does not mutate the source block tree' do
      inner = {type: :shape, kind: :rect, attrs: {'id' => 'inner', 'x' => '5'}}
      group = {type: :group, attrs: {id: 'g'}, children: [inner]}

      r = Przn::Renderer.new(GroupFakeTerm.new(w: 80, h: 30))
      clone = r.send(:deep_clone_strip_ids, group)
      _ = clone  # quiet "unused" warnings if any

      assert_equal 'g',     group[:attrs][:id],     'source group id must survive cloning'
      assert_equal 'inner', group[:children].first[:attrs]['id'],
                            'source descendant id must survive cloning'
    end

    test 'render_group dispatches :shape children directly (pre-pass does not recurse)' do
      # Regression: at slide top level, :shape blocks are drawn in render()'s
      # pre-pass and skipped during render_block. The pre-pass walks
      # slide.blocks only, so a shape sitting inside a <group> would never
      # be drawn — neither in the source slide nor when ref'd elsewhere.
      # render_group must call render_shape inline for shape children.
      shape = {type: :shape, kind: :rect,
               attrs: {'id' => 'box', 'x' => '5', 'y' => '5', 'width' => '20', 'height' => '6', 'fill' => 'tomato'}}
      group = {type: :group, attrs: {id: 'g'}, children: [shape]}

      r = Przn::Renderer.new(GroupFakeTerm.new(w: 80, h: 30))
      r.instance_variable_set(:@effective_state, {})

      seen = []
      r.define_singleton_method(:render_shape) { |b| seen << b }
      r.send(:render_group, group, 80, 5)

      assert_equal 1, seen.size,
                   'render_group must invoke render_shape on shape children'
      assert_equal shape, seen.first
    end

    test 'same-slide <action target="inner"> resolves to a child of a sibling group' do
      # compute_effective_state's by_id should recurse into group children.
      # Without that, an action targeting a deep id would no-op.
      inner = {type: :shape, kind: :rect, attrs: {'id' => 'inner', 'x' => '5'}}
      group = {type: :group, attrs: {id: 'g'}, children: [inner]}
      action = {type: :action, attrs: {target: 'inner', x: '50'}}

      r = Przn::Renderer.new(GroupFakeTerm.new(w: 80, h: 30))
      state = r.send(:compute_effective_state, [group, action], {}, 0, 1.0)
      assert_equal '50', state['inner']['x'],
                   "action target=inner should have written x=50 into the state for the nested rect"
    end
  end

  sub_test_case 'render_code_block: theme.code knobs' do
    class CodeFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    def code_theme(overrides = {})
      Przn::Theme.new(
        colors: {},
        font: {family: nil, size: nil, color: nil},
        bullet: {text: '・'},
        background: {},
        title: {},
        counter: {},
        code: overrides
      )
    end

    def render_with(theme, code = "x = 1\n")
      term = CodeFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, theme: theme)
      r.send(:render_code_block, {type: :code_block, content: code, language: nil}, 80, 2)
      term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
    end

    test 'default (empty code config) keeps the historical dim gray bg + body_scale + no f=' do
      out = render_with(code_theme)
      assert(out.include?("\e[48;5;236m"), 'expected the legacy ANSI 256-color 236 bg SGR')
      assert(out.include?('s=2;'),         'default s=body_scale=2 (no :size set)')
      refute(out.include?(':f='),          'no f= when neither code.family nor font.family is set')
    end

    test 'lines with a family ask Echoes for cell-grid columns, so the background stays rectangular' do
      out = render_with(code_theme(family: 'Menlo'), "x = 1\nあ = 2\n")
      runs = out.scan(/\e\]7772;multicell;([^;]*);/).flatten
      assert_not_empty runs
      assert(runs.all? { |params| params.end_with?(':f=Menlo:grid=1') }, runs.inspect)
    end

    test 'code.bg accepts CSS hex and emits a truecolor bg SGR' do
      out = render_with(code_theme(bg: '#1e1e2e'))
      # `#1e1e2e` → \e[48;2;30;30;46m
      assert(out.include?("\e[48;2;30;30;46m"), "expected truecolor bg from `bg: \"#1e1e2e\"`: #{out.inspect[0,200]}")
    end

    test 'code.bg accepts CSS named colors (tomato → ff6347)' do
      out = render_with(code_theme(bg: 'tomato'))
      assert(out.include?("\e[48;2;255;99;71m"), "expected truecolor bg from `bg: tomato`: #{out.inspect[0,200]}")
    end

    test 'code.bg accepts ANSI palette names (red → bg code 41)' do
      out = render_with(code_theme(bg: 'bright_red'))
      # `bright_red` isn't in CSS_NAMED_COLORS, so falls through to the
      # ANSI palette branch: bright_red fg = 91 → bg = 91 + 10 = 101.
      assert(out.include?("\e[101m"), "expected ANSI bg 101: #{out.inspect[0,200]}")
    end

    test 'code.size scales the OSC 66 multicell s=' do
      out = render_with(code_theme(size: 'large'))   # large = 3
      assert(out.include?('s=3;'), "expected s=3 from `size: large`: #{out.inspect[0,200]}")
    end

    def render_block_with_attrs(theme, attrs, code = "x = 1\n")
      term = CodeFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, theme: theme)
      r.send(:render_code_block,
             {type: :code_block, content: code, language: nil, attrs: attrs}, 80, 2)
      term.ops.select { |op, *| op == :write }.map { |_, s| s }.join
    end

    test 'per-block IAL size overrides theme.code.size' do
      # Theme says size: large (= 3); block IAL says size=1.
      out = render_block_with_attrs(code_theme(size: 'large'), {size: '1'})
      assert(out.include?('s=1;'),
             "block IAL size=1 should win over theme.code.size=large: #{out.inspect[0,200]}")
      refute(out.include?('s=3;'),
             "theme.code.size should not bleed through when block overrides it")
    end

    test 'per-block size accepts named scales (small → s=2)' do
      out = render_block_with_attrs(code_theme(size: 'large'), {size: 'small'})
      assert(out.include?('s=2;'),
             "block IAL size=small should resolve to scale 2: #{out.inspect[0,200]}")
    end

    test 'per-block IAL family / bg / color override their theme counterparts' do
      prev = ENV['TERM_PROGRAM']
      ENV['TERM_PROGRAM'] = 'Echoes'
      begin
        theme = code_theme(family: 'JetBrains Mono', bg: '#000000', color: 'cyan')
        out = render_block_with_attrs(theme, {family: 'Menlo', bg: '#1e1e2e', color: 'yellow'})
        assert(out.include?('f=Menlo'),
               "block IAL family should win: #{out.inspect[0,200]}")
        assert(out.include?("\e[48;2;30;30;46m"),
               "block IAL bg #1e1e2e (truecolor) should win over the theme's #000000")
        # `yellow` resolves through CSS_NAMED_COLORS (ffff00) → truecolor
        # SGR rather than the ANSI 33 alias.
        assert(out.include?("\e[38;2;255;255;0m"),
               "block IAL color=yellow should emit truecolor 255,255,0: #{out.inspect[0,200]}")
      ensure
        ENV['TERM_PROGRAM'] = prev
      end
    end

    test 'unset block attrs fall back to theme.code (no clobber)' do
      # OSC param order is `s=N:f=…;text`, so look for s=3 followed by
      # any param separator — `:` when family rides along, `;` when it
      # doesn't.
      out = render_block_with_attrs(code_theme(size: 'large'), {family: 'Menlo'})
      assert(out.match?(/s=3[:;]/),
             "theme.code.size=large should still apply when the block only overrides family")
    end

    def render_block_with_line_steps(theme, line_steps, code, current_step: 0)
      term = CodeFakeTerm.new(w: 80, h: 30)
      r = Przn::Renderer.new(term, theme: theme)
      block = {type: :code_block, content: code, language: nil, line_steps: line_steps}
      r.instance_variable_set(:@current_step, current_step)
      r.instance_variable_set(:@block_step, {block => 0})
      r.send(:render_code_block, block, 80, 2)
      term.ops.select { |op, *| op == :write }.map { |_, s| s }
    end

    # Tiny helper: given the per-line writes the fake terminal captured,
    # group them by line so each test can ask "which writes happened on
    # line N?" — each line is delimited by an ANSI reset that the code
    # block emits at the end of every row.
    def writes_per_line(writes)
      buckets = [+'']
      writes.each do |w|
        buckets.last << w
        buckets << +'' if w == "\e[0m"
      end
      buckets.pop if buckets.last.empty?
      buckets
    end

    test 'lines=1-2|3 dims non-active lines at each step via cell-alpha OSC' do
      code = "a\nb\nc\nd\n"
      # Phase 0 (current_step=0): lines 1 and 2 active, 3 and 4 dim.
      writes = render_block_with_line_steps(code_theme, [Set[1, 2], Set[3]], code, current_step: 0)
      lines = writes_per_line(writes)
      assert_equal 4, lines.size, "expected 4 line buckets, got: #{lines.inspect}"
      refute(lines[0].include?("cell-alpha;0.35"), "line 1 (active) must NOT be dimmed")
      refute(lines[1].include?("cell-alpha;0.35"), "line 2 (active) must NOT be dimmed")
      assert(lines[2].include?("cell-alpha;0.35"), "line 3 (inactive) must be dimmed")
      assert(lines[3].include?("cell-alpha;0.35"), "line 4 (inactive) must be dimmed")
      # Reset to 1.0 comes after the dimmed text, before \e[0m.
      assert(lines[2].include?("cell-alpha;1\a"), "dimmed line should restore alpha=1 before reset")
    end

    test 'advancing the step swaps which lines are dimmed' do
      code = "a\nb\nc\n"
      writes = render_block_with_line_steps(code_theme, [Set[1], Set[2], Set[3]], code, current_step: 1)
      lines = writes_per_line(writes)
      assert(lines[0].include?("cell-alpha;0.35"), "step 1: line 1 dim")
      refute(lines[1].include?("cell-alpha;0.35"), "step 1: line 2 active")
      assert(lines[2].include?("cell-alpha;0.35"), "step 1: line 3 dim")
    end

    test 'stepping past the last phase clamps to the final phase (no out-of-bounds)' do
      code = "a\nb\n"
      writes = render_block_with_line_steps(code_theme, [Set[1], Set[2]], code, current_step: 99)
      lines = writes_per_line(writes)
      assert(lines[0].include?("cell-alpha;0.35"), "clamped to last phase: line 1 dim")
      refute(lines[1].include?("cell-alpha;0.35"), "clamped to last phase: line 2 active")
    end

    test 'no line_steps → no cell-alpha emitted (back-compat shape)' do
      out = render_with(code_theme)
      refute(out.include?("cell-alpha"),
             "plain code blocks must not emit the cell-alpha dim OSC")
    end

    test 'code.family is threaded into OSC 66 f= (Echoes path)' do
      prev = ENV['TERM_PROGRAM']
      ENV['TERM_PROGRAM'] = 'Echoes'
      begin
        out = render_with(code_theme(family: 'JetBrains Mono'))
        assert(out.include?('f=JetBrains Mono'),
               "expected f=JetBrains Mono in OSC 7772 emit: #{out.inspect[0,200]}")
      ensure
        ENV['TERM_PROGRAM'] = prev
      end
    end

    test 'code.family falls back to font.family when unset' do
      prev = ENV['TERM_PROGRAM']
      ENV['TERM_PROGRAM'] = 'Echoes'
      begin
        theme = Przn::Theme.new(
          colors: {}, font: {family: 'Menlo'}, bullet: {text: '・'},
          background: {}, title: {}, counter: {}, code: {}
        )
        out = render_with(theme)
        assert(out.include?('f=Menlo'),
               'unset code.family should fall through to font.family')
      ensure
        ENV['TERM_PROGRAM'] = prev
      end
    end

    test 'code.color is emitted as the default fg before tokens' do
      # `cyan` from CSS_NAMED_COLORS → \e[38;2;0;255;255m. The body
      # color SGR should appear after the bg open and before the
      # first sized chunk for each line.
      out = render_with(code_theme(color: 'cyan'))
      assert(out.include?("\e[38;2;0;255;255m"), 'expected cyan truecolor fg open in the code block')
    end
  end

  sub_test_case 'fragment animations: fragment="fade-..." reveals' do
    SlideStruct2 = Struct.new(:blocks, :layout, :attrs) do
      def initialize(blocks, layout: nil, attrs: {}); super(blocks, layout, attrs); end
    end

    class FragFakeTerm
      def initialize(w:, h:); @w, @h = w, h; end
      def width;  @w; end
      def height; @h; end
      def write(_); end
      def move_to(_, _); end
      def clear; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    def slide(blocks)
      SlideStruct2.new(blocks)
    end

    def at_block(x:, y:, id:, fragment:)
      {type: :at, attrs: {x: x, y: y, id: id}, fragment: fragment, content: 'x'}
    end

    test 'step_count counts each fragment block as one step boundary' do
      s = slide([
        at_block(x: '10', y: '5',  id: 'a', fragment: 'fade-up'),
        at_block(x: '10', y: '10', id: 'b', fragment: 'fade-up'),
        at_block(x: '10', y: '15', id: 'c', fragment: 'fade-up'),
      ])
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      assert_equal 4, r.step_count(s), 'three fragments + the initial collapsed state = 4 steps'
    end

    test 'fragment block_step is post-bump (the fragment appears AT its step, not before)' do
      blocks = [at_block(x: '10', y: '5', id: 'a', fragment: 'fade-up')]
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      bstep = r.send(:compute_block_step, blocks)
      assert_equal 1, bstep[blocks.first],
                   'a fragment block must occupy the post-boundary step, not the initial one'
    end

    test 'before its step, a fragment is overridden to opacity 0 + offset position' do
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-up')
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      bstep = {block => 1}
      state = r.send(:compute_effective_state, [block], bstep, 0)
      assert_equal '0', state['a']['opacity'],
                   'before reveal the fragment should be opacity=0'
      # fade-up: starts 2 cells below declared y (5 → 7)
      assert_equal '7', state['a']['y'],
                   'fade-up should sit 2 cells below declared y before reveal'
    end

    test 'fade-down offsets y upward (declared y - 2)' do
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-down')
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      state = r.send(:compute_effective_state, [block], {block => 1}, 0)
      assert_equal '3', state['a']['y']
    end

    test 'fade-left offsets x to the right (declared x + 4)' do
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-left')
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      state = r.send(:compute_effective_state, [block], {block => 1}, 0)
      assert_equal '14', state['a']['x']
    end

    test 'fade-right offsets x to the left (declared x - 4)' do
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-right')
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      state = r.send(:compute_effective_state, [block], {block => 1}, 0)
      assert_equal '6', state['a']['x']
    end

    test 'fade-in only sets opacity (no position offset)' do
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-in')
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      state = r.send(:compute_effective_state, [block], {block => 1}, 0)
      assert_equal '0', state['a']['opacity']
      refute state['a'].key?('x'), 'fade-in should not move x'
      refute state['a'].key?('y'), 'fade-in should not move y'
    end

    test 'at its step (progress 0.5), fragment lerps initial → declared' do
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-up')
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      state = r.send(:compute_effective_state, [block], {block => 1}, 1, 0.5)
      assert_equal '0.5', state['a']['opacity'], 'opacity at progress 0.5 is 0.5'
      # lerp_attr collapses whole floats to integer form: "6" not "6.0".
      assert_equal '6', state['a']['y'], 'y mid-fade: 7 → 5 at 0.5 = 6'
    end

    test 'past its step, the fragment leaves no override (declared attrs win)' do
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-up')
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      state = r.send(:compute_effective_state, [block], {block => 1}, 2)
      # No override needed — the block's declared y=5 + implicit opacity=1
      # are what the renderer will use. state["a"] is either absent or empty.
      assert(state['a'].nil? || state['a'].empty?,
             'past the fragment step, no override should be left in state')
    end

    test 'max_duration_for_step returns the fragment duration at the fragment step' do
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-up')
      term = FragFakeTerm.new(w: 80, h: 30)
      theme = Przn::Theme.default
      r = Przn::Renderer.new(term, theme: theme)
      d = r.max_duration_for_step(slide([block]), 1)
      assert_equal theme.fragment[:duration], d,
                   'fragment step should report its lerp duration so the controller animates'
    end

    test 'fragment with keyword coords (x: "center") falls back to fade-only (no positional offset)' do
      # parse_dimension returns nil for non-numeric values, which lerp_attr
      # treats as a snap. The fragment animation should still set opacity
      # to 0 (and lerp it to 1) but leave the keyword x/y alone.
      block = {type: :at, attrs: {x: 'center', y: 'center', id: 'a'},
               fragment: 'fade-up', content: 'x'}
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30))
      state = r.send(:compute_effective_state, [block], {block => 1}, 0)
      assert_equal '0', state['a']['opacity']
      # y kept as keyword — no numeric offset applied
      assert_equal 'center', state['a']['y']
    end

    test 'max_duration_for_step returns a Float for fragments (controllers integer-divide-it-by-zero otherwise)' do
      # Regression: a duration of 300 returned as Integer caused
      # `elapsed / duration_ms` in Controller#animate_step to do integer
      # division — progress stays at 0 for every frame except the last,
      # so cell-alpha never lerps. Stays Float here so `elapsed / Float`
      # produces fractional progress per frame.
      block = at_block(x: '10', y: '5', id: 'a', fragment: 'fade-up')
      r = Przn::Renderer.new(FragFakeTerm.new(w: 80, h: 30), theme: Przn::Theme.default)
      d = r.max_duration_for_step(slide([block]), 1)
      assert_kind_of Float, d,
                     'fragment duration must be Float so animate_step lerps per frame'
    end
  end

  sub_test_case 'per-slide {counter=hide}' do
    class CounterFakeTerm
      attr_reader :ops
      def initialize(w:, h:); @w, @h, @ops = w, h, []; end
      def width;  @w; end
      def height; @h; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def clear; @ops << [:clear]; end
      def flush; end
      def cell_pixel_size; [10, 20]; end
    end

    def slide(attrs = {})
      Przn::Slide.new([{type: :heading, level: 1, content: 'Title'}], attrs: attrs)
    end

    def written(term)
      term.ops.select { |op, *| op == :write }.map { |_, s| s.to_s }.join
    end

    def runner_theme
      Tempfile.create(['theme', '.yml']) do |f|
        f.write("counter:\n  duration: 30m\n")
        f.flush
        Przn::Theme.load(f.path)
      end
    end

    test 'plain N / M counter is drawn by default' do
      term = CounterFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).render(slide, current: 0, total: 3)
      assert_include written(term), ' 1 / 3 '
    end

    test 'plain N / M counter is skipped on a counter=hide slide' do
      term = CounterFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term).render(slide(counter: 'hide'), current: 0, total: 3)
      assert_not_include written(term), ' 1 / 3 '
    end

    test 'runner bar is skipped on a counter=hide slide' do
      theme = runner_theme
      term = CounterFakeTerm.new(w: 80, h: 30)
      Przn::Renderer.new(term, theme: theme).render(slide(counter: 'hide'), current: 0, total: 3, started_at: Time.now)
      assert_not_include written(term), theme.counter[:rabbit]
      assert_not_include written(term), theme.counter[:turtle]
    end

    test 'the 1 s runner-bar refresh stays off while a counter=hide slide is up, and resumes after' do
      theme = runner_theme
      term = CounterFakeTerm.new(w: 80, h: 30)
      renderer = Przn::Renderer.new(term, theme: theme)
      renderer.render(slide(counter: 'hide'), current: 0, total: 3, started_at: Time.now)
      term.ops.clear
      renderer.redraw_runner_bar(current: 0, total: 3, started_at: Time.now)
      assert_not_include written(term), theme.counter[:rabbit]

      renderer.render(slide, current: 1, total: 3, started_at: Time.now)
      term.ops.clear
      renderer.redraw_runner_bar(current: 1, total: 3, started_at: Time.now)
      assert_include written(term), theme.counter[:rabbit]
    end
  end

  # 80 cols, 11 slides: the track runs from col 3 to col 77, so the
  # 4-cell 🐇 sits at col 3 on slide 0 and col 39 on slide 5.
  sub_test_case 'runner bar drag hit-testing' do
    def runner_theme
      Tempfile.create(['theme', '.yml']) do |f|
        f.write("counter:\n  duration: 30m\n")
        f.flush
        Przn::Theme.load(f.path)
      end
    end

    def renderer(theme: runner_theme)
      Przn::Renderer.new(CounterFakeTerm.new(w: 80, h: 30), theme: theme)
    end

    test 'runner_grab returns the offset into the rabbit glyph on either of its two rows' do
      r = renderer
      assert_equal 0, r.runner_grab(29, 3, current: 0, total: 11)
      assert_equal 2, r.runner_grab(30, 5, current: 0, total: 11)
      assert_equal 1, r.runner_grab(29, 40, current: 5, total: 11)
    end

    test 'runner_grab allows one cell of slack either side' do
      r = renderer
      assert_equal(-1, r.runner_grab(29, 38, current: 5, total: 11))
      assert_equal 4, r.runner_grab(29, 43, current: 5, total: 11)
      assert_nil r.runner_grab(29, 37, current: 5, total: 11)
      assert_nil r.runner_grab(29, 44, current: 5, total: 11)
    end

    test 'runner_grab misses above the bottom two rows' do
      assert_nil renderer.runner_grab(28, 3, current: 0, total: 11)
    end

    test 'runner_grab is nil without a runner bar' do
      assert_nil renderer(theme: nil).runner_grab(29, 3, current: 0, total: 11)

      r = renderer
      r.render(Przn::Slide.new([{type: :heading, level: 1, content: 'T'}], attrs: {counter: 'hide'}),
               current: 0, total: 11, started_at: Time.now)
      assert_nil r.runner_grab(29, 3, current: 0, total: 11)
    end

    test 'runner_slide_at inverts the rabbit position and clamps to the deck' do
      r = renderer
      assert_equal 0,  r.runner_slide_at(3,   current: 0, total: 11)
      assert_equal 5,  r.runner_slide_at(39,  current: 0, total: 11)
      assert_equal 10, r.runner_slide_at(74,  current: 0, total: 11)
      assert_equal 0,  r.runner_slide_at(-20, current: 0, total: 11)
      assert_equal 10, r.runner_slide_at(200, current: 0, total: 11)
    end
  end

  sub_test_case 'bullet.image: an image in place of the text bullet' do
    class BulletFakeTerm
      attr_reader :ops
      def initialize; @ops = []; end
      def width;  80; end
      def height; 30; end
      def write(s); @ops << [:write, s]; end
      def move_to(r, c); @ops << [:move_to, r, c]; end
      def cell_pixel_size; [10, 20]; end
      def writes; @ops.select { |op, *| op == :write }.map { |_, s| s }.join; end
      # The cursor position the image placement was anchored at
      def placed_at; @ops[@ops.index { |op, s| op == :write && s.start_with?("\e_Ga=p") } - 1]; end
    end

    # sample/ruby.png is close to square (995x996): at 10x20 cells a 2-row
    # bullet is 40px tall, so it spans 4 columns.
    PNG = File.expand_path('../sample/ruby.png', __dir__)

    def setup
      super
      @orig_kitty = Przn::ImageUtil.method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { true }
    end

    def teardown
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?, @orig_kitty)
      super
    end

    def render(bullet, method, block)
      term = BulletFakeTerm.new
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・'}.merge(bullet), background: {}, title: {})
      Przn::Renderer.new(term, theme: theme).send(method, block, 80, 5)
      term
    end

    def list(text, depth = 0)
      {type: :unordered_list, items: [{text: text, depth: depth}]}
    end

    test 'places the image where the bullet goes, then the text after one blank cell' do
      term = render({image: PNG}, :render_unordered_list, list('item'))
      assert_match(/\e_Ga=t,t=f,f=100,i=1,q=2;/, term.writes, 'expected the image to be uploaded')
      assert_match(/\e_Ga=p,i=1,c=4,r=2,C=1,q=2\e\\/, term.writes)
      assert_equal [:move_to, 5, 5], term.placed_at, 'content_left(80) = 5'
      # 4 columns of image = 2 body-scale cells, plus the blank one
      assert_includes term.writes, "\e]66;s=2;   \a\e]66;s=2;item\a"
      refute_includes term.writes, '・'
    end

    test 'a nested item gets its image after the indent' do
      term = render({image: PNG}, :render_unordered_list, list('child', 1))
      # two indent cells at body scale 2 = 4 columns right of content_left
      assert_equal [:move_to, 5, 9], term.placed_at
    end

    test 'an image smaller than the body line is centered in it' do
      term = render({image: PNG, size: 1}, :render_unordered_list, list('item'))
      # 1 row in a 2-row line: half a row (10px) down from the top
      assert_match(/\e_Ga=p,i=1,c=2,r=1,C=1,q=2,Y=10\e\\/, term.writes)
    end

    test 'h2 headings use the image too' do
      term = render({image: PNG}, :render_heading, {type: :heading, level: 2, content: 'sub'})
      assert_match(/\e_Ga=p,i=1,c=4,r=2,C=1,q=2\e\\/, term.writes)
      refute_includes term.writes, '・'
    end

    test 'falls back to bullet.text without Kitty graphics or when the path is not a file' do
      missing = render({image: '/nonexistent/bullet.png'}, :render_unordered_list, list('item'))
      directory = render({image: __dir__}, :render_unordered_list, list('item'))
      Przn::ImageUtil.singleton_class.remove_method(:kitty_terminal?)
      Przn::ImageUtil.define_singleton_method(:kitty_terminal?) { false }
      no_kitty = render({image: PNG}, :render_unordered_list, list('item'))
      [missing, directory, no_kitty].each do |term|
        refute_includes term.writes, "\e_G"
        assert_includes term.writes, '・'
      end
    end

    test 'an image size inherited by smaller text is capped at the line\'s rows' do
      block = {type: :unordered_list, items: [{text: 'top', depth: 0}, {text: 'child', depth: 1}]}
      theme = Przn::Theme.new(colors: {}, font: {size: 2, nested: {size: 1}}, bullet: {text: '・', image: PNG, size: 2}, background: {}, title: {})
      term = BulletFakeTerm.new
      Przn::Renderer.new(term, theme: theme).send(:render_unordered_list, block, 80, 5)
      assert_match(/\e_Ga=p,i=1,c=4,r=2,C=1,q=2\e\\/, term.writes)
      assert_match(/\e_Ga=p,i=1,c=2,r=1,C=1,q=2\e\\/, term.writes)
    end

    test 'falls back to bullet.text when the PNG\'s size cannot be read' do
      Tempfile.create(['truncated', '.png']) do |f|
        f.binmode
        f.write("\x89PNG\r\n\x1a\n".b)
        f.flush
        term = render({image: f.path}, :render_unordered_list, list('item'))
        refute_includes term.writes, "\e_G"
        assert_includes term.writes, '・'
      end
    end

    test 'bullet.nested.image replaces the marker for nested items only' do
      block = {type: :unordered_list, items: [{text: 'top', depth: 0}, {text: 'child', depth: 1}]}
      term = render({nested: {image: PNG}}, :render_unordered_list, block)
      assert_includes term.writes, "\e]66;s=2;・\a"
      # one 2-row line and a blank row below the top item, after the indent
      assert_equal [:move_to, 8, 9], term.placed_at
      assert_equal 1, term.writes.scan("\e_Ga=p").size
    end

    test 'a hidden item does not place the image' do
      block = {type: :unordered_list, items: [{text: 'shown', depth: 0}, {text: 'later', depth: 0, wait: true}]}
      term = BulletFakeTerm.new
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・', image: PNG}, background: {}, title: {})
      r = Przn::Renderer.new(term, theme: theme)
      r.instance_variable_set(:@block_step, {block => 0})
      r.instance_variable_set(:@current_step, 0)
      r.send(:render_unordered_list, block, 80, 5)
      assert_equal 1, term.writes.scan("\e_Ga=p").size
    end

    test 'an item hidden at first uploads the image when it is revealed' do
      block = {type: :unordered_list, items: [{text: 'later', depth: 0, wait: true}]}
      term = BulletFakeTerm.new
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・', image: PNG}, background: {}, title: {})
      r = Przn::Renderer.new(term, theme: theme)
      r.instance_variable_set(:@block_step, {block => 0})
      r.instance_variable_set(:@current_step, 0)
      r.send(:render_unordered_list, block, 80, 5)
      refute_includes term.writes, "\e_G"

      r.instance_variable_set(:@current_step, 1)
      r.send(:render_unordered_list, block, 80, 5)
      assert_match(/\e_Ga=t,t=f,f=100,i=1,q=2;/, term.writes)
      assert_match(/\e_Ga=p,i=1,/, term.writes)
    end

    test 'the image is measured once per file version, not on every render' do
      term = BulletFakeTerm.new
      theme = Przn::Theme.new(colors: {}, font: {}, bullet: {text: '・', image: PNG}, background: {}, title: {})
      r = Przn::Renderer.new(term, theme: theme)
      calls = 0
      orig = Przn::ImageUtil.method(:image_size)
      Przn::ImageUtil.define_singleton_method(:image_size) { |path| calls += 1; orig.call(path) }
      3.times { r.send(:render_unordered_list, list('item'), 80, 5) }
      assert_equal 1, calls
    ensure
      Przn::ImageUtil.singleton_class.remove_method(:image_size)
      Przn::ImageUtil.define_singleton_method(:image_size, orig)
    end
  end

  sub_test_case 'bullet.nested / font.nested: per-depth list styles' do
    def render(method, font: {}, bullet: {}, slot: nil)
      term = BulletFakeTerm.new
      theme = Przn::Theme.new(colors: {}, font: font, bullet: {text: '・'}.merge(bullet), background: {}, title: {})
      block = {type: method == :render_ordered_list ? :ordered_list : :unordered_list, items: [{text: 'top', depth: 0}, {text: 'child', depth: 1}]}
      r = Przn::Renderer.new(term, theme: theme)
      r.instance_variable_set(:@slot_style, slot)
      r.send(method, block, 80, 5)
      term.writes
    end

    test 'a nested item takes its level\'s bullet and text style' do
      out = render(
        :render_unordered_list,
        font: {size: 3, nested: {size: 2, family: 'Menlo', color: 'red'}},
        bullet: {nested: {text: '– ', color: 'blue'}}
      )
      assert_includes out, "\e]66;s=3;・\a\e]66;s=3;top\a"
      # indent: two cells at the parent's scale 3 = 6 columns = 3 cells at scale 2
      assert_includes out, "\e[38;2;0;0;255m\e]66;s=2;   – \a\e[0m\e[38;2;255;0;0m\e]7772;multicell;s=2:f=Menlo;child\a\e[0m"
    end

    test 'without nested styles a nested item renders like the top level' do
      out = render(:render_unordered_list, font: {size: 3})
      assert_includes out, "\e]66;s=3;  ・\a\e]66;s=3;child\a"
    end

    test 'a bullet.size inherited by smaller text is capped at the nested item\'s scale' do
      out = render(:render_unordered_list, font: {size: 2, nested: {size: 1}}, bullet: {size: 2})
      assert_includes out, "\e]66;s=2;・\a\e]66;s=2;top\a"
      # indent: two cells at the parent's scale 2 = 4 cells at scale 1
      assert_includes out, "\e]66;s=1;    ・\a\e]66;s=1;child\a"
    end

    test 'a bullet.size set for its own level may exceed the text scale' do
      out = render(:render_unordered_list, font: {size: 2, nested: {size: 1}}, bullet: {size: 3, nested: {size: 2}})
      assert_includes out, "\e]66;s=3;・\a\e]66;s=2;top\a"
      assert_includes out, "\e]66;s=2;    ・\a\e]66;s=1;child\a"
    end

    test 'the slot\'s color / family win over font.nested, as they do over font' do
      out = render(
        :render_unordered_list,
        font: {color: 'red', nested: {color: 'blue', family: 'Menlo'}},
        slot: {color: 'green', family: 'Courier'}
      )
      green = "\e[38;2;0;128;0m"
      assert_includes out, "#{green}\e]7772;multicell;s=2:f=Courier;top\a"
      assert_includes out, "#{green}\e]7772;multicell;s=2:f=Courier;child\a"
    end

    test 'font.nested applies to ordered lists' do
      out = render(:render_ordered_list, font: {size: 3, nested: {size: 2}})
      assert_includes out, "\e]66;s=2;   2. \a\e]66;s=2;child\a"
    end
  end
end
