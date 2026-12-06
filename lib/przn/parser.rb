# frozen_string_literal: true

require 'set'
require 'strscan'

module Przn
  module Parser
    # Size names → Kitty text sizing scale (1-7)
    SIZE_SCALES = {
      'xx-small' => 1,
      'x-small'  => 1,
      'small'    => 2,
      'large'    => 3,
      'x-large'  => 4,
      'xx-large' => 5,
      'xxx-large' => 6,
      'xxxx-large' => 7,
      '1' => 1, '2' => 2, '3' => 3, '4' => 4, '5' => 5, '6' => 6, '7' => 7
    }.freeze

    NAMED_COLORS = {
      'black' => 30, 'red' => 31, 'green' => 32, 'yellow' => 33,
      'blue' => 34, 'magenta' => 35, 'cyan' => 36, 'white' => 37,
      'bright_black' => 90, 'bright_red' => 91, 'bright_green' => 92,
      'bright_yellow' => 93, 'bright_blue' => 94, 'bright_magenta' => 95,
      'bright_cyan' => 96, 'bright_white' => 97
    }.freeze

    # HTML-ish attribute, three accepted value forms:
    #   key="value"   key='value'   key=bareword
    # The unquoted token excludes whitespace, `=`, `<`, `>`, `"`, `'` and
    # backtick, matching the spirit of HTML5's unquoted-attribute grammar.
    # `/` is intentionally NOT excluded so paths like `src=path/to/file`
    # work — which means self-closing tags need a space before `/>` when
    # the last attribute is unquoted (`<img src=foo.png />`).
    ATTR_RE_SRC = '[\w-]+=(?:"[^"]*"|\'[^\']*\'|[^\s=<>"\'`]+)'

    module_function

    def parse(markdown)
      slides = split_slides(markdown)
      Presentation.new(slides.map { |raw| parse_slide(raw) })
    end

    # Split on h1 headings (Rabbit-compatible)
    def split_slides(markdown)
      chunks = []
      current = +''
      in_fence = false

      markdown.each_line do |line|
        if line.match?(/\A\s*```/)
          in_fence = !in_fence
          current << line
        elsif !in_fence && line.match?(/\A#\s/)
          chunks << current unless current.strip.empty?
          current = +line
        else
          current << line
        end
      end
      chunks << current unless current.strip.empty?
      chunks
    end

    def parse_slide(raw)
      blocks = []
      slide_attrs = {}
      lines = raw.lines
      i = 0

      while i < lines.size
        line = lines[i]

        case line
        # <!-- ... --> block (single or multi line) — skip entirely.
        # Sibling of the kramdown `{::comment} ... {:/comment}` form.
        when /\A\s*<!--/
          # Same line? Skip just this line.
          i += 1 unless line.match?(/-->/)
          i += 1 while i < lines.size && !lines[i].match?(/-->/)

        # {::comment} ... {:/comment} block — skip entirely
        when /\A\s*\{::comment\}/
          i += 1
          i += 1 while i < lines.size && !lines[i].match?(/\{:\/comment\}/)

        # Block alignment: {:.center} or {:.right}
        when /\A\s*\{:\.(\w+)\}\s*\z/
          blocks << {type: :align, align: Regexp.last_match(1).to_sym}

        # Block alignment, XML form: <center>content</center> or <right>content</right>
        when /\A\s*<(center|right)>(.*)<\/\1>\s*\z/
          blocks << {type: :align, align: Regexp.last_match(1).to_sym}
          content = Regexp.last_match(2).dup
          blocks << {type: :wait} if strip_leading_wait!(content)
          blocks << {type: :paragraph, content: content}

        # Slide background (Echoes OSC 7772):
        #   <bg color="#..."/>                              — solid (bg-color)
        #   <bg from="#..." to="#..." angle="N"/>           — linear gradient (bg-gradient)
        # Attribute values may be double-quoted, single-quoted, or
        # unquoted (HTML5-ish — see ATTR_RE_SRC).
        when %r{\A\s*<bg((?:\s+#{ATTR_RE_SRC})*)\s*/>\s*\z}o
          blocks << {type: :bg, attrs: parse_xml_attrs(Regexp.last_match(1))}

        # Absolute-position text:
        #   <at x="N" y="N">content</at>
        #   {::at x="N" y="N"}content{:/at}
        # Content can include inline markup (size, color, font, bold, …).
        when %r{\A\s*<at((?:\s+#{ATTR_RE_SRC})+)\s*>(.*)</at>\s*\z}o
          blocks << {type: :at, attrs: parse_xml_attrs(Regexp.last_match(1)), content: Regexp.last_match(2)}
        when %r{\A\s*\{::at((?:\s+#{ATTR_RE_SRC})+)\}(.*)\{:/at\}\s*\z}o
          blocks << {type: :at, attrs: parse_xml_attrs(Regexp.last_match(1)), content: Regexp.last_match(2)}

        # Fenced code block. Optional kramdown-style IAL right after the
        # language lets one block override the theme's per-attribute
        # code defaults — typically `size` to shrink a long snippet to
        # one scale, or `family` / `color` / `bg` for a one-off look:
        #   ```ruby {size=1}
        #   ```ruby {size: small, family: Menlo}
        when /\A\s*```(\w*)\s*(?:\{([^}]*)\})?\s*\z/
          lang = Regexp.last_match(1)
          lang = nil if lang.empty?
          ial_inner = Regexp.last_match(2)
          attrs = ial_inner ? parse_ial_attrs(ial_inner) : nil
          code_lines = []
          i += 1
          while i < lines.size && !lines[i].match?(/\A\s*```\s*\z/)
            code_lines << lines[i]
            i += 1
          end
          # Check for kramdown IAL on next line: {: lang="ruby"}
          if (i + 1) < lines.size && lines[i + 1]&.match?(/\A\s*\{:/)
            i += 1
            if lines[i].match(/lang="(\w+)"/)
              lang = Regexp.last_match(1)
            end
            # Closing-line IAL can also carry per-block style overrides,
            # merged WITHOUT clobbering the opener IAL (opener wins).
            trailing = parse_ial_attrs(lines[i][/\{([^}]*)\}/, 1] || '')
            attrs = trailing.merge(attrs || {}) unless trailing.empty?
          end
          # ```mermaid is special-cased into its own block type — the
          # renderer shells out to mmdc to produce a PNG and places it
          # as an inline image. Per-block IAL (`{height=70%}`, etc.)
          # rides through on attrs to size the placement.
          block = if lang == 'mermaid'
                    {type: :mermaid, content: code_lines.join}
                  else
                    {type: :code_block, content: code_lines.join, language: lang}
                  end
          block[:attrs] = attrs if attrs && !attrs.empty?
          # Per-line highlight stepping: `{lines=1-2|3|4}` parses pipe-
          # separated step groups and emits one synthetic `<wait/>` per
          # extra group so the step counter advances naturally. The
          # renderer dims lines outside the active group via the
          # OSC 7772 cell-alpha pipeline.
          if attrs && (raw = attrs[:lines]) && (steps = parse_line_steps(raw))
            block[:line_steps] = steps
            blocks << block
            (steps.size - 1).times { blocks << {type: :wait} }
          else
            blocks << block
          end

        # Indented code block (4 spaces)
        when /\A {4}(.*)$/
          code_lines = [Regexp.last_match(1)]
          while (i + 1) < lines.size && lines[i + 1].match?(/\A {4}/)
            i += 1
            code_lines << lines[i].sub(/\A {4}/, '')
          end
          # Check for kramdown IAL: {: lang="ruby"}
          lang = nil
          if (i + 1) < lines.size && lines[i + 1]&.match?(/\A\s*\{:/)
            i += 1
            if lines[i].match(/lang="(\w+)"/)
              lang = Regexp.last_match(1)
            end
          end
          blocks << {type: :code_block, content: code_lines.join("\n") + "\n", language: lang}

        # h1 (slide title) — also accepts a trailing IAL with slide-level
        # metadata: `# Title {layout=name}` / `{:layout=name}` / `{layout: name}`.
        # The IAL is lifted off and stashed on slide_attrs; the heading
        # content keeps just the title text.
        when /\A#\s+(.*)/
          heading_body, ial_attrs = extract_h1_ial(Regexp.last_match(1).strip)
          blocks << {type: :heading, level: 1, content: heading_body}
          slide_attrs.merge!(ial_attrs)

        # Slot break inside a layout-driven slide. `<slot/>` advances to
        # the next slot; `<slot name="right"/>` jumps to that named slot.
        # Outside a layout, the block is a render-time no-op.
        when %r{\A\s*<slot((?:\s+#{ATTR_RE_SRC})*)\s*/>\s*\z}o
          attrs = parse_xml_attrs(Regexp.last_match(1))
          blocks << {type: :slot, name: attrs[:name]}

        # Step boundary for incremental reveals (Keynote-style "builds").
        # A `<wait/>` on its own line divides the slide's block sequence
        # into a group; the renderer renders all blocks up to the current
        # step and *reserves* layout space for the rest. Pressing Space
        # advances by one step before flipping to the next slide. A
        # leading `<wait/>` on a list item or paragraph (handled at the
        # respective push sites) is the same boundary scoped one notch
        # finer. Mid-text `<wait/>` is still silently dropped in
        # `parse_inline` — splitting a sentence mid-flow has no defined
        # rendering semantics yet.
        when %r{\A\s*<wait\s*/>\s*\z}, %r{\A\s*<wait>\s*</wait>\s*\z}, %r{\A\s*\{::wait/\}\s*\z}
          blocks << {type: :wait}

        # Action targeting a previously-id'd block. The renderer
        # accumulates these by step into an "effective state" map
        # (`{id => override_attrs}`) so when the target block renders
        # at the current step it picks up the new x / y / etc. instead
        # of its original attrs. `target=` is required; other attrs
        # ride through as overrides — typically x / y / z / opacity
        # but anything the target's renderer reads can be moved.
        when %r{\A\s*<action((?:\s+#{ATTR_RE_SRC})*)\s*/>\s*\z}o
          attrs = parse_xml_attrs(Regexp.last_match(1))
          if attrs[:target]
            block = {type: :action, attrs: attrs}
            # `duration="500ms"` / `"0.5s"` / plain `"500"` turns the
            # snap into a smooth interpolation. Unparseable values
            # silently fall back to instant — keeps a typo from
            # crashing the deck. See `parse_duration_ms`.
            if attrs[:duration] && (ms = parse_duration_ms(attrs[:duration]))
              block[:duration_ms] = ms
            end
            blocks << block
          end

        # Cross-slide content reference. `<ref id="x"/>` re-renders the
        # block whose original declaration carries `id="x"` (anywhere
        # in the deck) at the ref's position. Same-tag attrs on the
        # `<ref>` (typically x / y) override the source's, so the same
        # callout can appear in a new spot without copy-pasting its
        # content. Missing id is silently dropped, matching `<action>`.
        when %r{\A\s*<ref((?:\s+#{ATTR_RE_SRC})*)\s*/>\s*\z}o
          attrs = parse_xml_attrs(Regexp.last_match(1))
          blocks << {type: :ref, attrs: attrs} if attrs[:id]

        # Composite container — wraps an arbitrary sequence of child
        # blocks under one id. `<ref id="x"/>` resolves a group source
        # the same way it resolves any other id'd block, replaying the
        # whole bundle on another slide. The opening and closing tags
        # must each be alone on their own line (matches the line-level
        # parsing model the rest of the block-level dispatch uses). A
        # missing close tag or missing id is silently dropped — the
        # next h1 / end-of-input ends the implicit scan.
        when %r{\A\s*<group((?:\s+#{ATTR_RE_SRC})*)\s*>\s*\z}o
          group_attrs = parse_xml_attrs(Regexp.last_match(1))
          depth = 1
          scan = i + 1
          while scan < lines.size
            if lines[scan] =~ %r{\A\s*<group((?:\s+#{ATTR_RE_SRC})*)\s*>\s*\z}o
              depth += 1
            elsif lines[scan] =~ %r{\A\s*</group>\s*\z}
              depth -= 1
              break if depth == 0
            end
            scan += 1
          end
          if depth == 0 && group_attrs[:id]
            # Recurse on the inner lines via parse_slide so every existing
            # block-level construct (paragraph, <at>, <img>, shapes, even
            # nested <group>) works inside without duplicating the dispatch.
            # Throw away any incidental h1 IAL the inner content yields —
            # it belongs to the outer slide, not the group.
            inner_text = lines[(i + 1)...scan].join
            children = parse_slide(inner_text).blocks
            blocks << {type: :group, attrs: group_attrs, children: children}
            i = scan   # outer `i += 1` lands on the line after </group>
          end

        # h2-h6 (sub-headings within slide)
        when /\A(\#{2,6})\s+(.*)/
          level = Regexp.last_match(1).size
          text = Regexp.last_match(2).strip
          blocks << {type: :heading, level: level, content: text}

        # Block quote
        when /\A>\s?(.*)/
          quote_lines = [Regexp.last_match(1)]
          while (i + 1) < lines.size && (m = lines[i + 1].match(/\A>\s?(.*)/))
            i += 1
            quote_lines << m[1]
          end
          blocks << {type: :blockquote, content: quote_lines.join("\n")}

        # Table
        when /\A\|/
          table_lines = [line.strip]
          while (i + 1) < lines.size && lines[i + 1].match?(/\A\|/)
            i += 1
            table_lines << lines[i].strip
          end
          blocks << parse_table(table_lines)

        # Unordered list (* or - item)
        when /\A[*\-]\s+(.*)/
          items = []
          while i < lines.size && (lines[i].match?(/\A[*\-]\s+/) || lines[i].match?(/\A {2,}[*\-]\s+/) || lines[i].match?(/\A {2,}\S/))
            if lines[i].match(/\A(\s*)[*\-]\s+(.*)/)
              depth = Regexp.last_match(1).size / 2
              text = Regexp.last_match(2).dup
              item = {text: text, depth: depth}
              item[:wait] = true if strip_leading_wait!(text)
              items << item
            elsif lines[i].match(/\A {2,}(\S.*)/)
              # Continuation line
              items.last[:text] << ' ' << Regexp.last_match(1) if items.last
            else
              break
            end
            i += 1
          end
          i -= 1
          blocks << {type: :unordered_list, items: items}

        # Ordered list
        when /\A(\s*)\d+\.\s+(.*)/
          items = []
          while i < lines.size && lines[i].match?(/\A\s*\d+\.\s+/)
            lines[i].match(/\A(\s*)\d+\.\s+(.*)/)
            depth = Regexp.last_match(1).size / 3
            text = Regexp.last_match(2).dup
            item = {text: text, depth: depth}
            item[:wait] = true if strip_leading_wait!(text)
            items << item
            i += 1
          end
          i -= 1
          blocks << {type: :ordered_list, items: items}

        # Shape primitives — Keynote-style "Shapes and Lines". Each tag is
        # self-closing with the shape's geometry attrs (cells, or `N%` of
        # the terminal w/h) plus optional SVG paint attrs (fill, stroke,
        # stroke-width, opacity, …). The renderer composes each block into
        # a tiny self-contained SVG document shipped via the Kitty
        # Graphics Protocol — Echoes content-sniffs the payload and
        # rasterizes it through its native CoreGraphics fast path
        # (sub-millisecond for path-only SVGs, which these always are).
        when %r{\A\s*<(rect|circle|ellipse|line|polyline|polygon|arrow|path)((?:\s+#{ATTR_RE_SRC})*)\s*/>\s*\z}o
          kind = Regexp.last_match(1).to_sym
          attrs = parse_xml_attrs(Regexp.last_match(2)).transform_keys(&:to_s)
          blocks << {type: :shape, kind: kind, attrs: attrs}

        # Image, XML form: <img src="path" alt="..." title="..." {:attrs}/>
        # Equivalent to the markdown `![alt](src "title"){:attrs}` form below
        # — emits the same `:image` block so the renderer handles both
        # identically. `src` is required; all other attributes pass through
        # to `block[:attrs]` (string-keyed, matching markdown's IAL parse) so
        # `relative_height`, `width`, etc. work the same way.
        when %r{\A\s*<img((?:\s+#{ATTR_RE_SRC})+)\s*/>\s*\z}o
          raw = parse_xml_attrs(Regexp.last_match(1))
          path = raw.delete(:src)
          if path
            alt = raw.delete(:alt).to_s
            title = raw.delete(:title)
            attrs = raw.transform_keys(&:to_s)
            normalize_image_attrs!(attrs)
            blocks << {type: :image, path: path, alt: alt, title: title, attrs: attrs}
          end

        # Image: ![alt](path "title"){:attrs}
        when /\A!\[([^\]]*)\]\((\S+?)(?:\s+"([^"]*)")?\)(.*)/
          alt = Regexp.last_match(1)
          path = Regexp.last_match(2)
          title = Regexp.last_match(3)
          rest = Regexp.last_match(4).strip
          attrs = {}
          if rest.match(/\{([^}]+)\}/)
            parse_image_attrs(Regexp.last_match(1), attrs)
          elsif rest.match(/\{(.+)/) || ((i + 1) < lines.size && lines[i + 1]&.match?(/\A\s*\{/))
            attr_str = rest.sub(/\A\{:?\s*/, '')
            while !attr_str.include?('}') && (i + 1) < lines.size
              i += 1
              attr_str << ' ' << lines[i].strip
            end
            attr_str = attr_str.sub(/\}\s*\z/, '')
            parse_image_attrs(attr_str, attrs)
          end
          normalize_image_attrs!(attrs)
          blocks << {type: :image, path: path, alt: alt, title: title, attrs: attrs}

        # Definition list: term on one line, :   definition on next
        when /\A(\S.*)\s*\z/
          if (i + 1) < lines.size && lines[i + 1].match?(/\A:\s{3}/)
            term = Regexp.last_match(1).strip
            i += 1
            definition_lines = []
            while i < lines.size && lines[i].match?(/\A:\s{3}(.*)|\A {4}(.*)/)
              if lines[i].match(/\A:\s{3}(.*)/)
                definition_lines << Regexp.last_match(1)
              elsif lines[i].match(/\A {4}(.*)/)
                definition_lines << Regexp.last_match(1)
              end
              i += 1
            end
            i -= 1
            blocks << {type: :definition_list, term: term, definition: definition_lines.join("\n")}
          else
            content = Regexp.last_match(1).strip
            blocks << {type: :wait} if strip_leading_wait!(content)
            blocks << {type: :paragraph, content: content}
          end

        when /\A\s*\z/
          blocks << {type: :blank}

        else
          content = line.strip
          blocks << {type: :wait} if strip_leading_wait!(content)
          blocks << {type: :paragraph, content: content}
        end
        i += 1
      end

      hoist_fragment_attrs!(blocks)
      layout = slide_attrs.delete(:layout)
      Slide.new(blocks, layout: layout, attrs: slide_attrs)
    end

    # Pull `fragment="..."` off the attrs of `<at>` / `<img>` / shape
    # blocks and stash it on the block itself as `:fragment`. Auto-
    # generate an `id=` when none is present so the renderer's effective-
    # state machinery can target the block. Counter is per-slide; cross-
    # slide id collisions are fine because each slide computes its own
    # effective_state independently.
    def hoist_fragment_attrs!(blocks)
      counter = 0
      blocks.each do |block|
        next unless %i[at image shape].include?(block[:type])
        attrs = block[:attrs] or next
        fragment = attrs.delete(:fragment) || attrs.delete('fragment')
        next unless fragment
        block[:fragment] = fragment.to_s
        unless attrs[:id] || attrs['id']
          # Match the attr's existing key style — `:at` uses symbols,
          # `:image` and `:shape` use strings (their parsers run
          # `transform_keys(&:to_s)`).
          key = block[:type] == :at ? :id : 'id'
          attrs[key] = "__frag_#{counter}"
          counter += 1
        end
      end
    end

    # Pull a trailing IAL block off an h1's content. Accepted spellings:
    #   `Title {layout=name}`     — plain HTML-attr style
    #   `Title {:layout=name}`    — kramdown IAL (leading colon marker)
    #   `Title {layout: name}`    — YAML / JSON flow style (colon separator)
    # `=` and `:` are interchangeable separators. Values can be unquoted,
    # single-quoted, or double-quoted; unquoted excludes `,` and `}` so
    # multi-attr forms like `{layout: two-column, foo: bar}` parse cleanly.
    # If no key=value pairs are found inside the braces we leave the title
    # untouched — `# What about {curlies}?` shouldn't be munched.
    def extract_h1_ial(content)
      return [content, {}] unless content =~ /\A(.*?)\s*\{([^}]*)\}\s*\z/
      body  = Regexp.last_match(1)
      inner = Regexp.last_match(2)

      attrs = parse_ial_attrs(inner)
      return [content, {}] if attrs.empty?
      [body, attrs]
    end

    # Scan the inside of an IAL brace block for key=value / key: value
    # pairs and return a symbol-keyed hash. Accepts quoted (single /
    # double) and unquoted values; ignores a leading kramdown `:` so
    # `{:layout=name}` and `{layout=name}` parse the same. Empty inner
    # → {} (caller decides whether that's a parse failure or a no-op).
    def parse_ial_attrs(inner)
      stripped = inner.to_s.sub(/\A:?\s*/, '')
      attrs = {}
      stripped.scan(/(\w+)\s*[=:]\s*(?:"([^"]*)"|'([^']*)'|([^\s=:<>"',}]+))/) do |key, dq, sq, uq|
        attrs[key.to_sym] = dq || sq || uq
      end
      attrs
    end

    # HTML4-style <font face="..." size="..." color="..."> attributes.
    # Kramdown's {::font name="..."} legacy spelling for the family is also
    # accepted and folded into :face so the renderer has one shape to handle.
    def parse_font_attrs(str)
      attrs = parse_xml_attrs(str)
      attrs[:face] = attrs.delete(:name) if attrs.key?(:name) && !attrs.key?(:face)
      attrs.slice(:face, :size, :color)
    end

    # Parse a code-fence `lines=` spec into an array of line-number Sets
    # — one Set per pipe-separated step group. Inside a group, single
    # integers and `a-b` ranges separate by commas (quoted IAL value
    # required when commas are present, since `,` is the multi-attr
    # separator at the IAL level). Returns nil for malformed input so a
    # typo in the deck doesn't crash parsing.
    #
    #   "1-2|3|4"           → [Set[1, 2], Set[3], Set[4]]
    #   "1-2,4|3"           → [Set[1, 2, 4], Set[3]]
    #   "all" / "" / garbage → nil
    def parse_line_steps(spec)
      return nil if spec.nil?
      str = spec.to_s.strip
      return nil if str.empty? || str == 'all' || str == '*'

      groups = str.split('|').map do |group|
        set = group.split(',').each_with_object(Set.new) do |chunk, acc|
          chunk = chunk.strip
          next if chunk.empty?
          if (m = chunk.match(/\A(\d+)\s*-\s*(\d+)\z/))
            lo, hi = m[1].to_i, m[2].to_i
            (lo..hi).each { |n| acc << n }
          elsif chunk =~ /\A\d+\z/
            acc << chunk.to_i
          else
            return nil
          end
        end
        return nil if set.empty?
        set
      end
      groups.empty? ? nil : groups
    end

    # Generic attribute scanner — three value forms accepted:
    #   key="value"   key='value'   key=bareword
    # Returns a hash with symbolized keys. Doesn't validate which keys
    # are allowed; callers slice.
    def parse_xml_attrs(str)
      attrs = {}
      str.scan(/([\w-]+)=(?:"([^"]*)"|'([^']*)'|([^\s=<>"'`]+))/) do |key, dq, sq, uq|
        attrs[key.to_sym] = dq || sq || uq
      end
      attrs
    end

    # Parse a `duration=` value off `<action>` into milliseconds as a
    # Float. Accepts:
    #   "500ms"  → 500.0
    #   "0.5s"   →  500.0
    #   "500"    → 500.0   (unit-less = ms)
    # Returns nil for anything unparseable so a typo lets the action
    # quietly fall back to the snap (v2) behavior.
    def parse_duration_ms(raw)
      return nil if raw.nil?
      s = raw.to_s.strip
      if (m = s.match(/\A(\d+(?:\.\d+)?)ms\z/))
        m[1].to_f
      elsif (m = s.match(/\A(\d+(?:\.\d+)?)s\z/))
        m[1].to_f * 1000.0
      elsif (m = s.match(/\A(\d+(?:\.\d+)?)\z/))
        m[1].to_f
      end
    end

    def parse_image_attrs(str, attrs)
      str = str.sub(/\A:?\s*/, '')
      str.scan(/([\w-]+)=['"]([^'"]*)['"]/) do |key, value|
        attrs[key.tr('-', '_')] = value
      end
    end

    # Rewrite `height="N%"` / `width="N%"` into the canonical
    # `relative_height="N"` / `relative_width="N"` the renderer reads.
    # Values without a `%` suffix pass through unchanged (and are
    # ignored downstream); an explicit `relative_*` already on the
    # block wins so authors can mix forms without surprise.
    def normalize_image_attrs!(attrs)
      if (h = attrs['height']) && (m = h.match(/\A(\d+)%\z/))
        attrs.delete('height')
        attrs['relative_height'] ||= m[1]
      end
      if (w = attrs['width']) && (m = w.match(/\A(\d+)%\z/))
        attrs.delete('width')
        attrs['relative_width'] ||= m[1]
      end
    end

    def parse_table(lines)
      rows = []
      lines.each do |line|
        next if line.match?(/\A\|[-|:\s]+\|\s*\z/)  # separator row

        cells = line.split('|').map(&:strip).reject(&:empty?)
        rows << cells
      end
      {type: :table, header: rows.first, rows: rows.drop(1)}
    end

    # Parse inline text with Rabbit-compatible markup
    def parse_inline(text)
      segments = []
      scanner = StringScanner.new(text)

      until scanner.eos?
        if scanner.scan(/<size=(?:"([^"]*)"|'([^']*)'|([^>\s]+))>(.*?)<\/size>/)
          value = scanner[1] || scanner[2] || scanner[3]
          push_with_breaks(segments, scanner[4]) { |chunk| [:tag, chunk, value] }
        elsif scanner.scan(/<color=(?:"([^"]*)"|'([^']*)'|([^>\s]+))>(.*?)<\/color>/)
          value = scanner[1] || scanner[2] || scanner[3]
          push_with_breaks(segments, scanner[4]) { |chunk| [:tag, chunk, value] }
        elsif scanner.scan(/\{::tag\s+name="([^"]+)"\}(.*?)\{:\/tag\}/)
          # Rabbit-compatible kramdown spelling; covers both size and color.
          push_with_breaks(segments, scanner[2]) { |chunk| [:tag, chunk, scanner[1]] }
        elsif scanner.scan(%r{<font((?:\s+#{ATTR_RE_SRC})+)\s*>(.*?)</font>}o)
          font_attrs = parse_font_attrs(scanner[1])
          push_with_breaks(segments, scanner[2]) { |chunk| [:font, chunk, font_attrs] }
        elsif scanner.scan(%r{\{::font((?:\s+#{ATTR_RE_SRC})+)\}(.*?)\{:/font\}}o)
          font_attrs = parse_font_attrs(scanner[1])
          push_with_breaks(segments, scanner[2]) { |chunk| [:font, chunk, font_attrs] }
        elsif scanner.scan(/<note>(.*?)<\/note>/)
          push_with_breaks(segments, scanner[1]) { |chunk| [:note, chunk] }
        elsif scanner.scan(/\{::note\}(.*?)\{:\/note\}/)
          push_with_breaks(segments, scanner[1]) { |chunk| [:note, chunk] }
        elsif scanner.scan(/<sup>(.*?)<\/sup>/)
          push_with_breaks(segments, scanner[1]) { |chunk| [:sup, chunk] }
        elsif scanner.scan(/<wait\s*\/>/) || scanner.scan('{::wait/}')
          # skip wait markers in inline text
        elsif scanner.scan(/<br\s*\/?>/i)
          # Force a line break inside the current paragraph. All three
          # spellings — `<br>`, `<br/>`, `<br />` — collapse to a
          # `:break` sentinel that wrap_segments closes the current
          # line on.
          segments << [:break]
        elsif scanner.scan('&lt;')
          segments << [:text, '<']
        elsif scanner.scan('&gt;')
          segments << [:text, '>']
        elsif scanner.scan('&amp;')
          segments << [:text, '&']
        elsif scanner.scan(/`([^`]+)`/)
          segments << [:code, scanner[1]]
        elsif scanner.scan(/\*\*(.+?)\*\*/)
          segments << [:bold, scanner[1]]
        elsif scanner.scan(/\*(.+?)\*/)
          segments << [:italic, scanner[1]]
        # CommonMark spelling of bold / italic via underscores. Word-boundary
        # guards (`(?<!\w)` / `(?!\w)`) keep `snake_case` and `foo__bar__baz`
        # identifiers literal — only flanking underscores count.
        elsif scanner.scan(/(?<!\w)__(.+?)__(?!\w)/)
          segments << [:bold, scanner[1]]
        elsif scanner.scan(/(?<!\w)_(.+?)_(?!\w)/)
          segments << [:italic, scanner[1]]
        elsif scanner.scan(/~~(.+?)~~/)
          segments << [:strikethrough, scanner[1]]
        else
          segments << [:text, scanner.scan(/[^`*~_{<&]+|./)]
        end
      end

      # Coalesce adjacent :text segments. The scanner has to bail to a
      # single-character `.` when it sees `&` so the `&lt;` / `&gt;` /
      # `&amp;` entity matches can run on the next iteration, which
      # leaves a bare `&` as its own segment and fragments the
      # surrounding text. Merging them back together means one OSC 66
      # multicell sequence per typeset run — important for h1 titles
      # under a proportional font, where Echoes pads each run
      # independently and stray segments become visible gaps.
      segments.each_with_object([]) do |seg, acc|
        if seg[0] == :text && acc.last && acc.last[0] == :text
          acc.last[1] = acc.last[1] + seg[1]
        else
          acc << seg
        end
      end
    end

    # Push a styled segment to `segments`, splitting its inner content
    # on `<br>` so a `<br>` written inside a `<size>` / `<color>` /
    # `<font>` / `<note>` etc. wrapper closes the current line the same
    # way it would inside plain text. Without this, the `.*?` inside
    # the wrapper regex captures `<br>` literally and the styled
    # segment carries it as text.
    # Leading `<wait/>` (or `{::wait/}`) on a list item or paragraph.
    # When matched, mutate the source text to drop the marker plus any
    # trailing whitespace before the real content; callers attach a
    # step-boundary flag to the surrounding block.
    LEADING_WAIT_RE = %r{\A(?:<wait\s*/>|<wait>\s*</wait>|\{::wait/\})\s*}
    def strip_leading_wait!(text)
      !!text.sub!(LEADING_WAIT_RE, '')
    end

    BR_RE = /<br\s*\/?>/i
    def push_with_breaks(segments, content)
      chunks = content.split(BR_RE, -1)
      chunks.each_with_index do |chunk, i|
        segments << yield(chunk) unless chunk.empty?
        segments << [:break] if i < chunks.size - 1
      end
    end
  end
end
