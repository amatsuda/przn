# frozen_string_literal: true

# Patch Prawn's line wrapping to break at CJK character boundaries.
# Prawn's default scan_pattern only breaks at spaces and hyphens,
# which prevents wrapping for languages like Japanese that have no word spaces.
module PrawnCJKLineWrap
  private

  CJK_CHARS = "\u3000-\u9FFF\uF900-\uFAFF\uFF01-\uFF60"

  def scan_pattern(encoding = ::Encoding::UTF_8)
    # CJK wrapping only applies to UTF-8; fall back to original for other encodings (e.g. AFM fonts)
    return super unless encoding == ::Encoding::UTF_8

    ebc = break_chars(encoding)
    eshy = soft_hyphen(encoding)
    ehy = hyphen(encoding)
    ews = whitespace(encoding)

    patterns = [
      "[^#{CJK_CHARS}#{ebc}]+#{eshy}",
      "[^#{CJK_CHARS}#{ebc}]+#{ehy}+",
      "[^#{CJK_CHARS}#{ebc}]+",
      "[#{CJK_CHARS}]",
      "[#{ews}]+",
      "#{ehy}+[^#{ebc}]*",
      eshy.to_s
    ]

    Regexp.new(patterns.join('|'))
  end
end

module Przn
  # Legacy PDF export via Prawn — renders the deck directly into a vector
  # PDF without touching the terminal. Diverges from what's on screen for
  # any feature the live renderer adds (OSC 66 sized text, OSC 7772
  # backgrounds, proportional fonts) but works headlessly.
  def self.export_pdf_prawn(file, output, theme: nil)
    markdown = File.read(file)
    presentation = Parser.parse(markdown)
    base_dir = File.dirname(File.expand_path(file))
    PrawnPdfExporter.new(presentation, base_dir: base_dir, theme: theme).export(output)
    puts "Generated: #{output}"
  end

  class PrawnPdfExporter
    PAGE_WIDTH  = 960
    PAGE_HEIGHT = 540
    DEFAULT_FONT_SIZE = 18
    DEFAULT_SCALE_TO_PT = {
      1 => 10, 2 => 18, 3 => 24, 4 => 32,
      5 => 40, 6 => 48, 7 => 56
    }.freeze

    DEFAULT_SCALE = Renderer::DEFAULT_SCALE

    COLOR_MAP = {
      'red' => 'FF5555', 'green' => '50FA7B', 'yellow' => 'F1FA8C', 'blue' => '6272A4',
      'magenta' => 'FF79C6', 'cyan' => '8BE9FD', 'white' => 'F8F8F2',
      'bright_red' => 'FF6E6E', 'bright_green' => '69FF94', 'bright_yellow' => 'FFFFA5',
      'bright_blue' => 'D6ACFF', 'bright_magenta' => 'FF92DF', 'bright_cyan' => 'A4FFFF',
      'bright_white' => 'FFFFFF'
    }.freeze

    # Fallback palette used when the theme leaves a colour unset and
    # no legacy `colors.*` key fills in either. These are hex (no `#`)
    # so they can flow straight into `pdf.fill_color`.
    DEFAULT_CODE_BG = '313244'
    DEFAULT_DIM     = '6c7086'

    def initialize(presentation, base_dir: '.', theme: nil)
      @presentation = presentation
      @base_dir = base_dir
      @theme = theme || Theme.default
      @bg_color = @theme.background && @theme.background[:color]
      @fg_color = @theme.font[:color] || '000000'
      # Resolve in priority order:
      #   1. new `theme.code` keys (terminal & PDF share them)
      #   2. legacy `theme.colors.*` (back-compat for decks that haven't
      #      migrated yet — accepted on read but no longer documented)
      #   3. hardcoded default
      #
      # The page-number footer reads `counter.color` first so the same
      # theme key styles the counter in both the terminal and PDF paths.
      colors = @theme.colors || {}
      @code_bg = sanitize_hex(@theme.code[:bg]) || colors[:code_bg] || DEFAULT_CODE_BG
      # `code.color` styles ALL code text — fenced blocks and inline
      # `<code>` segments alike. Used to be split into two knobs
      # (`colors.inline_code` for inline only, body fg for fenced)
      # for no real reason beyond historical defaults.
      @code_color = sanitize_hex(@theme.code[:color]) || colors[:inline_code] || @fg_color
      @counter_color = sanitize_hex(@theme.counter[:color]) || colors[:dim] || DEFAULT_DIM
      @dim_color = colors[:dim] || DEFAULT_DIM
      # `theme.font.size` is now an OSC 66 scale (1–7), matching
      # title.size — meaningful to the terminal renderer, not to
      # this PDF path. Prawn keeps its own fixed point-size table.
      @scale_to_pt = DEFAULT_SCALE_TO_PT
    end

    # Reduce a theme colour value to a 6-digit hex string (no `#`) so
    # Prawn's `fill_color` / `stroke_color` can consume it directly.
    # The terminal-side resolver accepts CSS / ANSI named colours via
    # CSS_NAMED_COLORS, but Prawn doesn't have that table — named
    # values fall through to the legacy `colors.*` back-compat key
    # and then to the hardcoded default in the PDF path.
    def sanitize_hex(value)
      return nil if value.nil?
      s = value.to_s.strip.sub(/\A#/, '')
      s.match?(/\A[0-9a-fA-F]{6}\z/) ? s : nil
    end

    # Fallback font paths when fc-match is not available.
    # Prawn's ttfunk requires TrueType outlines (glyf table), not CFF-based fonts.
    FONT_SEARCH_PATHS = [
      -> { File.join(Dir.home, 'Library/Fonts/NotoSansJP-Regular.ttf') },
      -> { Dir.glob('/usr/share/fonts/**/NotoSansCJK-Regular.ttc').first },
      -> { Dir.glob('/usr/share/fonts/**/NotoSansJP-Regular.ttf').first },
      -> { File.join(Dir.home, 'Library/Fonts/HackGen-Regular.ttf') },
      -> { '/Library/Fonts/Arial Unicode.ttf' },
      -> { '/System/Library/Fonts/Supplemental/Arial Unicode.ttf' }
    ].freeze

    FALLBACK_FONT_FAMILIES = %w[NotoSansCJK NotoSansJP HackGen].freeze

    def export(output_path)
      require 'prawn'
      Prawn::Text::Formatted::LineWrap.prepend(PrawnCJKLineWrap) unless Prawn::Text::Formatted::LineWrap < PrawnCJKLineWrap

      pdf = Prawn::Document.new(
        page_size: [PAGE_WIDTH, PAGE_HEIGHT],
        margin: 0
      )

      register_fonts(pdf)

      @presentation.slides.each_with_index do |slide, si|
        pdf.start_new_page unless si == 0
        render_slide(pdf, slide, si)
      end

      pdf.render_file(output_path)
    end

    private

    def register_fonts(pdf)
      font_path, family = find_font
      return unless font_path

      if font_path.end_with?('.ttc')
        pdf.font_families.update(
          'CJK' => {
            normal: {file: font_path, font: 0},
            bold:   {file: font_path.sub('W3', 'W6').then { |p| File.exist?(p) ? p : font_path }, font: 0},
            italic: {file: font_path, font: 0}
          }
        )
      else
        bold_path = find_bold_font(font_path, family)
        pdf.font_families.update(
          'CJK' => {
            normal: font_path,
            bold:   bold_path,
            italic: font_path
          }
        )
      end

      pdf.font 'CJK'
      @font_registered = true

      register_emoji_fallback(pdf, font_path)
      register_inline_fonts(pdf)
    end

    # Pre-register every font family referenced by an inline <font face="..."> /
    # {::font name="..."} tag, so build_formatted_text can use it as a Prawn
    # font: option. Families that fontconfig can't locate are silently dropped
    # — those runs render in the default font instead of erroring.
    def register_inline_fonts(pdf)
      @registered_inline_fonts = {}
      inline_font_families.each do |family|
        next if @registered_inline_fonts.key?(family) || family == 'CJK'

        path = fc_find(family)
        next unless path
        bold_path = find_bold_font(path, family)
        pdf.font_families.update(family => {
          normal: path,
          bold: bold_path,
          italic: path
        })
        @registered_inline_fonts[family] = true
      rescue StandardError
        next
      end
    end

    def inline_font_families
      families = []
      @presentation.slides.each do |slide|
        slide.blocks.each do |b|
          texts = []
          texts << b[:content] if b[:content].is_a?(String)
          texts << b[:term] if b[:term].is_a?(String)
          texts << b[:definition] if b[:definition].is_a?(String)
          if b[:items].is_a?(Array)
            b[:items].each { |it| texts << it[:text] if it[:text].is_a?(String) }
          end
          if b[:rows].is_a?(Array)
            (Array(b[:header]) + b[:rows].flatten).each { |c| texts << c if c.is_a?(String) }
          end
          texts.each do |text|
            text.scan(/<font((?:\s+\w+="[^"]+")+)\s*>/) do
              families << Parser.parse_font_attrs(Regexp.last_match(1))[:face]
            end
            text.scan(/\{::font((?:\s+\w+="[^"]+")+)\}/) do
              families << Parser.parse_font_attrs(Regexp.last_match(1))[:face]
            end
          end
        end
      end
      families.compact.uniq
    end

    def find_font
      family = @theme.font[:family]

      if family
        path = fc_find(family)
        return [path, family] if path
      end

      FALLBACK_FONT_FAMILIES.each do |name|
        path = fc_find(name)
        return [path, name] if path
      end

      FONT_SEARCH_PATHS.each do |finder|
        path = finder.call
        return [path, nil] if path && File.exist?(path)
      end
      [nil, nil]
    end

    def find_bold_font(normal_path, family)
      if family
        path = fc_find(family, style: 'Bold')
        return path if path
      end

      bold_path = normal_path.sub(/Regular|Medium/, 'Bold').sub(/-[^-]*\./, '-Bold.')
      File.exist?(bold_path) ? bold_path : normal_path
    end

    def register_emoji_fallback(pdf, primary_font_path)
      emoji_path = find_emoji_font
      return unless emoji_path
      return if emoji_path == primary_font_path

      pdf.font_families.update(
        'Emoji' => { normal: emoji_path, bold: emoji_path, italic: emoji_path }
      )
      pdf.fallback_fonts = ['Emoji']
    rescue StandardError
      nil
    end

    EMOJI_FONT_FAMILIES = ['Noto Emoji'].freeze

    def find_emoji_font
      EMOJI_FONT_FAMILIES.each do |name|
        path = fc_find(name)
        next unless path
        # Only use fonts with glyf outlines (not SBIX/COLR bitmap-only fonts)
        ttf = TTFunk::File.open(path)
        return path if ttf.directory.tables.key?('glyf')
      rescue StandardError
        next
      end
      nil
    end

    # Find a font file by family name using fc-list.
    # fc-list does exact family matching (unlike fc-match which always returns something).
    # We parse fc-list output directly to get the file path, preferring the requested style.
    def fc_find(family, style: nil)
      output = IO.popen(['fc-list', family, '--format=%{file}\n'], &:read)&.strip
      return nil if output.nil? || output.empty?

      paths = output.lines.map(&:strip).uniq.select { |p| p.end_with?('.ttf', '.ttc') && File.exist?(p) }
      return nil if paths.empty?

      # Prefer the path whose filename matches the requested style (default: Regular)
      keyword = style || 'Regular'
      paths.find { |p| File.basename(p) =~ /[-_]#{keyword}\b/i } || paths.first
    rescue Errno::ENOENT
      nil
    end

    def render_slide(pdf, slide, slide_index)
      draw_background(pdf)

      margin_x = PAGE_WIDTH / 16.0
      content_width = PAGE_WIDTH - margin_x * 2

      if slide_index == 0
        # Title slide: vertically center
        total_h = estimate_slide_height(slide, content_width, pdf)
        y = (PAGE_HEIGHT + total_h) / 2.0
      else
        y = PAGE_HEIGHT - 20
      end

      pending_align = nil
      slide.blocks.each do |block|
        if block[:type] == :align
          pending_align = block[:align]
        else
          y = render_block(pdf, block, margin_x, content_width, y, align: pending_align)
          pending_align = nil
        end
      end

      # Page number — reads `theme.counter.color` like the terminal's
      # bottom-right counter does, so a single theme key styles both.
      # Skipped on a `{counter=hide}` slide, as in the terminal.
      unless slide.attrs[:counter].to_s == 'hide'
        total = @presentation.total
        status = "#{slide_index + 1} / #{total}"
        pdf.fill_color @counter_color
        pdf.text_box status, at: [0, 16], width: PAGE_WIDTH - 10, height: 14, size: 8, align: :right
        pdf.fill_color @fg_color
      end
    end

    def draw_background(pdf)
      return unless @bg_color

      pdf.canvas do
        pdf.fill_color @bg_color
        pdf.fill_rectangle [0, PAGE_HEIGHT], PAGE_WIDTH, PAGE_HEIGHT
      end
      pdf.fill_color @fg_color
    end

    def render_block(pdf, block, margin_x, content_width, y, align: nil)
      case block[:type]
      when :heading         then render_heading(pdf, block, margin_x, content_width, y)
      when :paragraph       then render_paragraph(pdf, block, margin_x, content_width, y, align: align)
      when :code_block      then render_code_block(pdf, block, margin_x, content_width, y)
      when :unordered_list  then render_unordered_list(pdf, block, margin_x, content_width, y)
      when :ordered_list    then render_ordered_list(pdf, block, margin_x, content_width, y)
      when :definition_list then render_definition_list(pdf, block, margin_x, content_width, y)
      when :blockquote      then render_blockquote(pdf, block, margin_x, content_width, y)
      when :table           then render_table(pdf, block, margin_x, content_width, y)
      when :image           then render_image(pdf, block, margin_x, content_width, y)
      when :ref             then render_ref(pdf, block, margin_x, content_width, y, align: align)
      when :group           then render_group(pdf, block, margin_x, content_width, y, align: align)
      when :blank           then y - @scale_to_pt[DEFAULT_SCALE]
      else y - @scale_to_pt[DEFAULT_SCALE]
      end
    end

    # Walk a `<group>`'s children, threading y through each child's
    # render. Same atomic-container semantics as the terminal renderer's
    # render_group: align flows through; waits / actions pass without
    # advancing y; everything else dispatches to render_block. v1
    # caveat: positioned children (`<at>`, shapes) inherit the existing
    # Prawn fallback limitation — neither type is drawn in PDF today.
    def render_group(pdf, block, margin_x, content_width, y, align: nil)
      pending_align = align
      (block[:children] || []).each do |child|
        case child[:type]
        when :align  then pending_align = child[:align]
        when :wait, :action then next
        else
          y = render_block(pdf, child, margin_x, content_width, y, align: pending_align)
          pending_align = nil
        end
      end
      y
    end

    # Look up the source block by id and re-dispatch through render_block.
    # Mirrors the terminal renderer's render_ref. PDF parity is partial in
    # v1: refs to flow blocks (paragraph / list / code / blockquote /
    # heading / table / image) render; refs to `<at>` or shapes match
    # the source's existing Prawn limitation (those types aren't drawn
    # in PDF today regardless).
    def render_ref(pdf, block, margin_x, content_width, y, align: nil)
      id = block[:attrs] && (block[:attrs][:id] || block[:attrs]['id'])
      return y unless id
      source = @presentation.find_by_id(id)
      return y unless source

      # Deep-clone the source (so a group source's children don't share
      # storage with the deck) and strip ids from every descendant —
      # mirrors the terminal renderer's render_ref semantics.
      synthetic = deep_clone_strip_ids(source)
      src_attrs = source[:attrs] || {}
      merged = synthetic[:attrs]
      (block[:attrs] || {}).each do |k, v|
        next if k.to_s == 'id'
        if src_attrs.key?(k.to_sym)
          merged[k.to_sym] = v
        elsif src_attrs.key?(k.to_s)
          merged[k.to_s] = v
        elsif k.is_a?(Symbol)
          merged[k] = v
        else
          merged[k.to_s] = v
        end
      end

      render_block(pdf, synthetic, margin_x, content_width, y, align: align)
    end

    # Recursive clone with every node's `id` stripped — same shape as
    # the terminal renderer's helper. Kept local to the exporter (~10
    # lines, no shared base class) rather than reaching across module
    # boundaries.
    def deep_clone_strip_ids(block)
      cloned = block.dup
      attrs = (block[:attrs] || {}).dup
      attrs.delete(:id)
      attrs.delete('id')
      cloned[:attrs] = attrs
      if block[:children].is_a?(Array)
        cloned[:children] = block[:children].map { |c| deep_clone_strip_ids(c) }
      end
      cloned
    end

    def render_heading(pdf, block, margin_x, content_width, y)
      text = block[:content]
      if block[:level] == 1
        scale = KittyText::HEADING_SCALES[1]
        pt = @scale_to_pt[scale]
        # h1 spans get the bold heading weight, except spans that are
        # already italic — Prawn would look up a `bold_italic` variant
        # which the CJK fallback font doesn't ship, and the heading
        # would crash. The italic span keeps its emphasis; the rest
        # of the title stays bold.
        formatted = build_formatted_text(text, pt).map do |f|
          styles = f[:styles] || []
          styles = styles | [:bold] unless styles.include?(:italic)
          f.merge(styles: styles)
        end
        h = render_formatted(pdf, formatted, at: [margin_x, y], width: content_width, align: :center)
        y - h - heading_margin(pt)
      else
        pt = @scale_to_pt[DEFAULT_SCALE]
        prefix = [{text: bullet, size: pt, color: @fg_color, styles: [:bold]}]
        formatted = prefix + build_formatted_text(text, pt)
        h = render_formatted(pdf, formatted, at: [margin_x, y], width: content_width)
        y - h - 4
      end
    end

    def render_paragraph(pdf, block, margin_x, content_width, y, align: nil)
      text = block[:content]
      scale = max_inline_scale(text) || DEFAULT_SCALE
      pt = @scale_to_pt[scale]
      formatted = build_formatted_text(text, pt)
      align_sym = align || :left

      h = render_formatted(pdf, formatted, at: [margin_x, y], width: content_width, align: align_sym)
      y - h - 2
    end

    def render_code_block(pdf, block, margin_x, content_width, y)
      code_lines = block[:content].lines.map(&:chomp)
      return y - @scale_to_pt[DEFAULT_SCALE] if code_lines.empty?

      pt = @scale_to_pt[DEFAULT_SCALE] * 0.7
      line_height = pt * 1.4
      padding = 8
      box_height = code_lines.size * line_height + padding * 2

      # Draw background
      pdf.fill_color @code_bg
      pdf.fill_rounded_rectangle [margin_x, y], content_width, box_height, 4
      pdf.fill_color @fg_color

      code_y = y - padding
      code_lines.each do |line|
        # Replace leading spaces with non-breaking spaces to preserve indentation
        preserved = line.sub(/\A +/) { |m| "\u00A0" * m.length }
        pdf.text_box preserved, at: [margin_x + padding, code_y], width: content_width - padding * 2, height: line_height, size: pt, color: @code_color, overflow: :shrink_to_fit
        code_y -= line_height
      end

      y - box_height - 6
    end

    def render_unordered_list(pdf, block, margin_x, content_width, y)
      pt = @scale_to_pt[DEFAULT_SCALE]
      block[:items].each do |item|
        depth = item[:depth] || 0
        indent = depth * pt
        prefix = [{text: bullet(depth), size: pt, color: @fg_color}]
        formatted = prefix + build_formatted_text(item[:text], pt)
        h = render_formatted(pdf, formatted, at: [margin_x + indent, y], width: content_width - indent)
        y -= h + 6
      end
      y
    end

    def render_ordered_list(pdf, block, margin_x, content_width, y)
      pt = @scale_to_pt[DEFAULT_SCALE]
      block[:items].each_with_index do |item, i|
        depth = item[:depth] || 0
        indent = depth * pt
        prefix = [{text: "#{i + 1}. ", size: pt, color: @fg_color}]
        formatted = prefix + build_formatted_text(item[:text], pt)
        h = render_formatted(pdf, formatted, at: [margin_x + indent, y], width: content_width - indent)
        y -= h + 6
      end
      y
    end

    def render_definition_list(pdf, block, margin_x, content_width, y)
      pt = @scale_to_pt[DEFAULT_SCALE]

      # Term (bold)
      formatted = build_formatted_text(block[:term], pt).map { |f| f.merge(styles: (f[:styles] || []) | [:bold]) }
      h = render_formatted(pdf, formatted, at: [margin_x, y], width: content_width)
      y -= h + 2

      # Definition (indented)
      indent = pt * 1.5
      block[:definition].each_line do |line|
        formatted = build_formatted_text(line.chomp, pt)
        h = render_formatted(pdf, formatted, at: [margin_x + indent, y], width: content_width - indent)
        y -= h + 2
      end
      y - 4
    end

    def render_blockquote(pdf, block, margin_x, content_width, y)
      pt = @scale_to_pt[DEFAULT_SCALE]
      indent = pt

      block[:content].each_line do |line|
        formatted = build_formatted_text(line.chomp, pt).map { |f| f.merge(color: @dim_color) }
        h = render_formatted(pdf, formatted, at: [margin_x + indent, y], width: content_width - indent)

        # Draw pipe
        pdf.fill_color @dim_color
        pdf.fill_rectangle [margin_x, y], 2, h
        pdf.fill_color @fg_color

        y -= h + 2
      end
      y - 4
    end

    def render_table(pdf, block, margin_x, content_width, y)
      pt = @scale_to_pt[DEFAULT_SCALE] * 0.8
      row_height = pt * 1.6
      all_rows = [block[:header]] + block[:rows]
      num_cols = block[:header]&.size || 0
      return y if num_cols == 0

      col_width = content_width / num_cols.to_f

      all_rows.each_with_index do |cells, ri|
        next unless cells

        cells.each_with_index do |cell, ci|
          x = margin_x + ci * col_width
          styles = ri == 0 ? [:bold] : []
          pdf.formatted_text_box [{text: cell, size: pt, color: @fg_color, styles: styles}],
            at: [x + 4, y], width: col_width - 8, height: row_height, overflow: :shrink_to_fit
        end
        y -= row_height

        # Separator after header
        if ri == 0
          pdf.stroke_color @dim_color
          pdf.line_width 0.5
          pdf.stroke_horizontal_line margin_x, margin_x + content_width, at: y + row_height * 0.3
          pdf.stroke_color @fg_color
        end
      end
      y - 4
    end

    def render_image(pdf, block, margin_x, content_width, y)
      path = resolve_image_path(block[:path])
      return y - @scale_to_pt[DEFAULT_SCALE] unless File.exist?(path)

      begin
        max_h = PAGE_HEIGHT * 0.6
        if (rh = block[:attrs]['relative_height'])
          max_h = PAGE_HEIGHT * rh.to_i / 100.0
        end

        img_size = ImageUtil.image_size(path)
        return y - @scale_to_pt[DEFAULT_SCALE] unless img_size

        img_w, img_h = img_size
        scale = [content_width / img_w.to_f, max_h / img_h.to_f, 1.0].min
        display_w = img_w * scale
        display_h = img_h * scale
        img_x = margin_x + (content_width - display_w) / 2.0

        pdf.image path, fit: [content_width, max_h], at: [img_x, y]
        y - display_h - 6
      rescue Prawn::Errors::UnsupportedImageType
        y - @scale_to_pt[DEFAULT_SCALE]
      end
    end

    def resolve_image_path(path)
      return path if File.absolute_path?(path) == path
      File.expand_path(path, @base_dir)
    end

    def build_formatted_text(text, default_pt)
      segments = Parser.parse_inline(text)
      segments.map { |segment|
        type = segment[0]
        content = segment[1]

        case type
        when :tag
          tag_name = segment[2]
          if (scale = Parser::SIZE_SCALES[tag_name])
            {text: content, size: @scale_to_pt[scale], color: @fg_color}
          elsif (hex = COLOR_MAP[tag_name])
            {text: content, size: default_pt, color: hex}
          elsif tag_name.match?(/\A[0-9a-fA-F]{6}\z/)
            {text: content, size: default_pt, color: tag_name.upcase}
          else
            {text: content, size: default_pt, color: @fg_color}
          end
        when :font
          attrs = segment[2].is_a?(Hash) ? segment[2] : {}
          run = {text: content, size: default_pt, color: @fg_color}
          if attrs[:face] && @registered_inline_fonts&.key?(attrs[:face])
            run[:font] = attrs[:face]
          end
          if attrs[:size] && (scale = Parser::SIZE_SCALES[attrs[:size]])
            run[:size] = @scale_to_pt[scale]
          end
          if attrs[:color]
            run[:color] = if (hex = COLOR_MAP[attrs[:color]])
                            hex
                          elsif attrs[:color].match?(/\A[0-9a-fA-F]{6}\z/)
                            attrs[:color].upcase
                          else
                            @fg_color
                          end
          end
          run
        when :bold
          {text: content, size: default_pt, color: @fg_color, styles: [:bold]}
        when :italic
          {text: content, size: default_pt, color: @fg_color, styles: [:italic]}
        when :strikethrough
          {text: content, size: default_pt, color: @fg_color, styles: [:strikethrough]}
        when :code
          {text: " #{content} ", size: default_pt * 0.85, color: @code_color}
        when :note
          {text: content, size: default_pt * 0.7, color: @dim_color}
        when :sup
          {text: content, size: default_pt, color: @fg_color, styles: [:superscript]}
        when :text
          {text: content, size: default_pt, color: @fg_color}
        else
          {text: content.to_s, size: default_pt, color: @fg_color}
        end
      }
    end

    def max_inline_scale(text)
      max = 0
      text.scan(/\{::tag\s+name="([^"]+)"\}/) do
        scale = Parser::SIZE_SCALES[$1]
        max = scale if scale && scale > max
      end
      max > 0 ? max : nil
    end

    def heading_margin(pt)
      pt * 0.5
    end

    def estimate_slide_height(slide, content_width, pdf)
      h = 0
      slide.blocks.each do |block|
        case block[:type]
        when :heading
          scale = block[:level] == 1 ? KittyText::HEADING_SCALES[1] : DEFAULT_SCALE
          h += @scale_to_pt[scale] + (block[:level] == 1 ? heading_margin(@scale_to_pt[scale]) : 4)
        when :paragraph
          scale = max_inline_scale(block[:content]) || DEFAULT_SCALE
          h += @scale_to_pt[scale] + 2
        when :code_block
          lines = block[:content].lines.size
          pt = @scale_to_pt[DEFAULT_SCALE] * 0.7
          h += lines * pt * 1.4 + 16 + 6
        when :unordered_list
          h += block[:items].size * (@scale_to_pt[DEFAULT_SCALE] + 6)
        when :ordered_list
          h += block[:items].size * (@scale_to_pt[DEFAULT_SCALE] + 6)
        when :definition_list
          pt = @scale_to_pt[DEFAULT_SCALE]
          h += pt + 2 + block[:definition].lines.size * (pt + 2) + 4
        when :blockquote
          pt = @scale_to_pt[DEFAULT_SCALE]
          h += block[:content].lines.size * (pt + 2) + 4
        when :table
          pt = @scale_to_pt[DEFAULT_SCALE] * 0.8
          rows = (block[:header] ? 1 : 0) + block[:rows].size
          h += rows * pt * 1.6 + 4
        when :image
          h += PAGE_HEIGHT * 0.4
        when :blank
          h += @scale_to_pt[DEFAULT_SCALE]
        when :align
          # no height
        else
          h += @scale_to_pt[DEFAULT_SCALE]
        end
      end
      h
    end

    # Render formatted text and return actual rendered height
    def render_formatted(pdf, formatted, at:, width:, align: :left)
      box = Prawn::Text::Formatted::Box.new(
        formatted, at: at, width: width, align: align,
        overflow: :shrink_to_fit, document: pdf
      )
      box.render
      box.height
    end

    def bullet(depth = 0)
      @font_registered ? @theme.bullet_at(depth)[:text] : '-'
    end

  end
end
