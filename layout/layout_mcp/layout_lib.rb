# LayOut helper library for the LayOut MCP connector.
# The connector sends this file into SketchUp (through the SketchUp MCP extension's
# eval_ruby) and reloads it whenever its contents change. Every tool opens the
# .layout file, changes it, and saves it, so nothing is held open between calls.
# LayOut paper coordinates are inches, origin at the page's top-left, y down.

module LayoutMCP
  VERSION = '__LAYOUT_MCP_VERSION__'
  TITLE_LAYER = 'Title Block'

  module_function

  def dispatch(tool, args)
    meth = "t_#{tool}"
    raise "Unknown LayOut tool: #{tool}" unless respond_to?(meth)
    JSON.generate(send(meth, args || {}))
  end

  # ---- helpers --------------------------------------------------------------

  def pt(x, y)
    Geom::Point2d.new(x.to_f, y.to_f)
  end

  def box(x, y, w, h)
    Geom::Bounds2d.new(x.to_f, y.to_f, w.to_f, h.to_f)
  end

  def open_doc(path)
    raise 'path is required' if path.to_s.empty?
    raise "LayOut file not found: #{path}" unless File.exist?(path)
    Layout::Document.open(path)
  end

  def pages_of(doc)
    list = []
    doc.pages.each { |p| list << p }
    list
  end

  # page: 1-based number or page name; nil = first page
  def find_page(doc, page)
    list = pages_of(doc)
    return list.first if page.nil? || page.to_s.empty?
    if page.is_a?(Integer) || page.to_s =~ /\A\d+\z/
      i = page.to_i
      raise "Page #{i} doesn't exist (document has #{list.size})" unless i.between?(1, list.size)
      return list[i - 1]
    end
    found = list.find { |p| p.name == page.to_s }
    raise "No page named #{page.inspect}. Pages: #{list.map(&:name).join(', ')}" unless found
    found
  end

  def layers_of(doc)
    list = []
    doc.layers.each { |l| list << l }
    list
  end

  # Named layer (created if missing), else the first unlocked layer.
  def find_layer(doc, name)
    list = layers_of(doc)
    if name && !name.to_s.empty?
      l = list.find { |x| x.name == name.to_s }
      return l if l
      return doc.layers.add(name.to_s)
    end
    list.find { |x| !x.locked? } || list.first
  end

  def color(c)
    return nil if c.nil? || c.to_s.empty?
    c.is_a?(Array) ? Sketchup::Color.new(*c) : Sketchup::Color.new(c.to_s)
  end

  def text_style!(ent, a)
    s = ent.style
    s.font_size = a['size'].to_f if a['size']
    s.font_family = a['font'].to_s if a['font']
    s.text_bold = a['bold'] ? true : false if a.key?('bold')
    s.text_italic = a['italic'] ? true : false if a.key?('italic')
    if a['align']
      s.text_alignment = { 'left' => Layout::Style::ALIGN_LEFT,
                           'center' => Layout::Style::ALIGN_CENTER,
                           'right' => Layout::Style::ALIGN_RIGHT }.fetch(a['align'].to_s, Layout::Style::ALIGN_LEFT)
    end
    col = color(a['color'])
    s.text_color = col if col
    ent.style = s
    ent
  end

  def stroke_style!(ent, a)
    s = ent.style
    s.stroke_width = (a['stroke_width'] || 1.0).to_f
    col = color(a['stroke_color'])
    s.stroke_color = col if col
    fill = color(a['fill'])
    if fill
      s.solid_filled = true
      s.fill_color = fill
    else
      s.solid_filled = false
    end
    ent.style = s
    ent
  end

  def add!(doc, ent, a, page = nil)
    page ||= find_page(doc, a['page'])
    doc.add_entity(ent, find_layer(doc, a['layer']), page)
    ent
  end

  def bounds_h(b)
    ul = b.upper_left
    { x: ul.x.to_f.round(3), y: ul.y.to_f.round(3), w: b.width.to_f.round(3), h: b.height.to_f.round(3) }
  end

  def entity_h(e, i)
    h = { index: i, type: e.class.name.sub('Layout::', ''), bounds: (bounds_h(e.bounds) rescue nil) }
    h[:layer] = (e.layer_instance.definition.name rescue nil)
    case e
    when Layout::FormattedText
      h[:text] = e.plain_text.to_s[0, 200]
    when Layout::SketchUpModel
      h[:scene] = (e.scenes[e.current_scene] rescue nil)
      h[:scale] = (e.scale rescue nil)
      h[:scale_text] = (scale_text(e.scale) rescue nil)
      h[:render_mode] = (e.render_mode rescue nil)
    end
    h
  end

  def scale_text(s)
    return nil unless s && s > 0
    ft = 1.0 / s / 12.0
    ft >= 1 ? %(1" = #{ft.round(2)}') : %(1" = #{(1.0 / s).round(2)}")
  end

  def page_entities(page)
    list = []
    page.entities.each { |e| list << e }
    list
  end

  def save!(doc, path)
    doc.save(path)
    { saved: path }
  end

  # ---- tools ----------------------------------------------------------------

  def t_new(a)
    path = a['path'].to_s
    raise 'path is required (ends in .layout)' if path.empty?
    raise "#{path} already exists (pass overwrite: true to replace it)" if File.exist?(path) && !a['overwrite']
    tpl = a['template'].to_s
    doc = tpl.empty? ? Layout::Document.new : Layout::Document.new(tpl)
    pi = doc.page_info
    pi.width = a['width'].to_f if a['width']
    pi.height = a['height'].to_f if a['height']
    first = pages_of(doc).first
    first.name = a['first_page_name'].to_s if first && a['first_page_name']
    doc.save(path)
    t_info('path' => path)
  end

  def t_info(a)
    doc = open_doc(a['path'])
    pi = doc.page_info
    {
      path: a['path'],
      page_size_in: { width: pi.width.to_f, height: pi.height.to_f },
      layers: layers_of(doc).map { |l| { name: l.name, shared: (l.shared? rescue nil), locked: (l.locked? rescue nil) } },
      pages: pages_of(doc).each_with_index.map do |p, i|
        { number: i + 1, name: p.name,
          entities: page_entities(p).each_with_index.map { |e, j| entity_h(e, j) } }
      end
    }
  end

  def t_add_page(a)
    doc = open_doc(a['path'])
    p = doc.pages.add(a['name'] ? a['name'].to_s : nil)
    save!(doc, a['path'])
    { page_number: pages_of(doc).index { |x| x.name == p.name } + 1, name: p.name }
  end

  def t_rename_page(a)
    doc = open_doc(a['path'])
    p = find_page(doc, a['page'])
    p.name = a['name'].to_s
    save!(doc, a['path']).merge(name: p.name)
  end

  def t_scenes(a)
    m = Sketchup.active_model
    skp = a['skp'].to_s
    if skp.empty? || (m && File.expand_path(m.path.to_s).casecmp?(File.expand_path(skp)))
      raise 'No model open in SketchUp' unless m
      return { skp: m.path, unsaved_changes: m.modified?,
               note: (m.modified? ? 'The model has unsaved changes; LayOut reads the saved file, so save in SketchUp first.' : nil),
               scenes: m.pages.map(&:name) }
    end
    vp = Layout::SketchUpModel.new(skp, box(0, 0, 1, 1))
    { skp: skp, scenes: vp.scenes }
  end

  def t_add_viewport(a)
    doc = open_doc(a['path'])
    m = Sketchup.active_model
    skp = a['skp'].to_s
    skp = m.path.to_s if skp.empty? && m
    raise 'No SketchUp file given and the open model has never been saved' if skp.empty?
    raise "SketchUp file not found: #{skp}" unless File.exist?(skp)
    vp = Layout::SketchUpModel.new(skp, box(a['x'], a['y'], a['w'], a['h']))
    names = vp.scenes
    if a['scene'] && !a['scene'].to_s.empty?
      idx = names.index(a['scene'].to_s)
      raise "Scene #{a['scene'].inspect} not found. Scenes: #{names.join(', ')}" unless idx
      vp.current_scene = idx
    end
    if a['render_mode']
      vp.render_mode = { 'raster' => Layout::SketchUpModel::RASTER_RENDER,
                         'vector' => Layout::SketchUpModel::VECTOR_RENDER,
                         'hybrid' => Layout::SketchUpModel::HYBRID_RENDER }.fetch(a['render_mode'].to_s)
    end
    if a['scale']
      vp.perspective = false if vp.perspective?
      vp.scale = a['scale'].to_f
      vp.preserve_scale_on_resize = true
    end
    vp.line_weight = a['line_weight'].to_f if a['line_weight']
    vp.display_background = a['background'] ? true : false if a.key?('background')
    add!(doc, vp, a)
    vp.render if vp.render_needed?
    out = save!(doc, a['path'])
    warn = (m && File.expand_path(m.path.to_s).casecmp?(File.expand_path(skp)) && m.modified?) ?
             'SketchUp has unsaved changes; the viewport shows the last saved version.' : nil
    out.merge(viewport: entity_h(vp, nil), warning: warn)
  end

  def t_update_viewport(a)
    doc = open_doc(a['path'])
    page = find_page(doc, a['page'])
    vps = page_entities(page).select { |e| e.is_a?(Layout::SketchUpModel) }
    raise 'No viewports on that page' if vps.empty?
    vp = vps[(a['viewport'] || 1).to_i - 1] or raise "Viewport #{a['viewport']} doesn't exist (page has #{vps.size})"
    if a['scene']
      idx = vp.scenes.index(a['scene'].to_s) or raise "Scene not found. Scenes: #{vp.scenes.join(', ')}"
      vp.current_scene = idx
    end
    if a['scale']
      vp.perspective = false if vp.perspective?
      vp.scale = a['scale'].to_f
    end
    if a['render_mode']
      vp.render_mode = { 'raster' => Layout::SketchUpModel::RASTER_RENDER,
                         'vector' => Layout::SketchUpModel::VECTOR_RENDER,
                         'hybrid' => Layout::SketchUpModel::HYBRID_RENDER }.fetch(a['render_mode'].to_s)
    end
    vp.bounds = box(a['x'], a['y'], a['w'], a['h']) if a['x'] && a['y'] && a['w'] && a['h']
    vp.line_weight = a['line_weight'].to_f if a['line_weight']
    vp.update if a['refresh'] && vp.respond_to?(:update)
    vp.render if vp.render_needed?
    save!(doc, a['path']).merge(viewport: entity_h(vp, nil))
  end

  def t_add_text(a)
    doc = open_doc(a['path'])
    txt = a['text'].to_s
    ent = if a['w'] && a['h']
            Layout::FormattedText.new(txt, box(a['x'], a['y'], a['w'], a['h']))
          else
            Layout::FormattedText.new(txt, pt(a['x'], a['y']), Layout::FormattedText::ANCHOR_TYPE_TOP_LEFT)
          end
    add!(doc, ent, a)
    text_style!(ent, a)
    save!(doc, a['path']).merge(entity: entity_h(ent, nil))
  end

  def t_add_rectangle(a)
    doc = open_doc(a['path'])
    ent = Layout::Rectangle.new(box(a['x'], a['y'], a['w'], a['h']))
    add!(doc, ent, a)
    stroke_style!(ent, a)
    save!(doc, a['path']).merge(entity: entity_h(ent, nil))
  end

  def t_add_line(a)
    doc = open_doc(a['path'])
    pts = a['points'] || []
    raise 'points needs at least two [x, y] pairs' if pts.size < 2
    ent = Layout::Path.new(pt(*pts[0]), pt(*pts[1]))
    pts[2..-1].each { |p| ent.append_point(pt(*p)) }
    ent.close if a['closed'] && ent.respond_to?(:close)
    add!(doc, ent, a)
    stroke_style!(ent, a)
    save!(doc, a['path']).merge(entity: entity_h(ent, nil))
  end

  def t_add_dimension(a)
    doc = open_doc(a['path'])
    ent = Layout::LinearDimension.new(pt(a['x1'], a['y1']), pt(a['x2'], a['y2']), (a['offset'] || 0.25).to_f)
    add!(doc, ent, a)
    save!(doc, a['path']).merge(entity: entity_h(ent, nil))
  end

  def t_add_image(a)
    doc = open_doc(a['path'])
    raise "Image not found: #{a['image']}" unless File.exist?(a['image'].to_s)
    ent = Layout::Image.new(a['image'].to_s, box(a['x'], a['y'], a['w'], a['h']))
    add!(doc, ent, a)
    save!(doc, a['path']).merge(entity: entity_h(ent, nil))
  end

  # Border plus a title strip down the right edge. Returns the drawing area
  # left over for viewports.
  def t_add_title_block(a)
    doc = open_doc(a['path'])
    page = find_page(doc, a['page'])
    pi = doc.page_info
    pw = pi.width.to_f
    ph = pi.height.to_f
    m = (a['margin'] || 0.5).to_f
    lm = (a['left_margin'] || [m, 1.0].max).to_f
    tw = (a['strip_width'] || (pw >= 17 ? 3.0 : 2.0)).to_f
    layer = find_layer(doc, a['layer'] || TITLE_LAYER)
    put = lambda do |ent|
      doc.add_entity(ent, layer, page)
      ent
    end
    line = lambda do |x1, y1, x2, y2, w|
      stroke_style!(put.call(Layout::Path.new(pt(x1, y1), pt(x2, y2))), 'stroke_width' => w)
    end
    text = lambda do |s, x, y, w, h, opts|
      return if s.nil? || s.to_s.empty?
      ent = put.call(Layout::FormattedText.new(s.to_s, box(x, y, w, h)))
      text_style!(ent, { 'font' => a['font'] || 'Arial' }.merge(opts))
    end

    bx = lm
    by = m
    bw = pw - lm - m
    bh = ph - 2 * m
    stroke_style!(put.call(Layout::Rectangle.new(box(bx, by, bw, bh))), 'stroke_width' => 2.0)
    sx = bx + bw - tw
    line.call(sx, by, sx, by + bh, 1.5)

    f = a['fields'] || {}
    pad = 0.12
    iw = tw - 2 * pad
    y = by + pad
    big = pw >= 17 ? 1.0 : 0.7
    logo = a['logo'].to_s
    unless logo.empty?
      raise "Logo not found: #{logo}" unless File.exist?(logo)
      rep = Sketchup::ImageRep.new(logo)
      lw = iw
      lh = lw * rep.height.to_f / rep.width
      max_h = (a['logo_height'] || 1.2 * big).to_f
      if lh > max_h
        lh = max_h
        lw = lh * rep.width.to_f / rep.height
      end
      put.call(Layout::Image.new(logo, box(sx + pad + (iw - lw) / 2, y, lw, lh)))
      y += lh + pad
      line.call(sx, y, sx + tw, y, 0.75)
      y += pad
    end
    rows = [
      ['company', 14 * big, true, 0.6],
      ['company_info', 7 * big, false, 0.7],
      ['project', 12 * big, true, 0.75],
      ['project_info', 7 * big, false, 0.8],
      ['sheet_title', 13 * big, true, 0.75]
    ]
    rows.each do |key, size, bold, h|
      next if f[key].to_s.empty?
      text.call(f[key], sx + pad, y, iw, h * big, 'size' => size, 'bold' => bold)
      y += h * big + 0.05
      line.call(sx, y, sx + tw, y, 0.75)
      y += pad
    end

    # bottom-up: sheet number box, then the small info rows
    nh = 1.1 * big
    ny = by + bh - nh
    line.call(sx, ny, sx + tw, ny, 1.5)
    text.call('SHEET', sx + pad, ny + 0.05, iw, 0.2, 'size' => 6 * big, 'bold' => true)
    text.call(f['sheet_number'], sx + pad, ny + 0.25 * big, iw, nh - 0.3 * big,
              'size' => 30 * big, 'bold' => true, 'align' => 'center')
    small = [['SCALE', 'scale'], ['DATE', 'date'], ['DRAWN BY', 'drawn_by'], ['CHECKED', 'checked_by'],
             ['JOB NO.', 'job_number'], ['REVISION', 'revision']].reject { |_, k| f[k].to_s.empty? }
    rh = 0.42 * big
    yy = ny
    small.reverse_each do |label, key|
      yy -= rh
      line.call(sx, yy, sx + tw, yy, 0.5)
      text.call(label, sx + pad, yy + 0.03, iw, 0.16 * big, 'size' => 5.5 * big, 'bold' => true)
      text.call(f[key], sx + pad, yy + 0.17 * big, iw, rh - 0.18 * big, 'size' => 8 * big)
    end
    if f['notes'] && !f['notes'].to_s.empty? && yy - y > 1
      text.call(f['notes'], sx + pad, y, iw, yy - y - pad, 'size' => 6.5 * big)
    end

    out = save!(doc, a['path'])
    gap = 0.25
    out.merge(drawing_area: { x: (bx + gap).round(3), y: (by + gap).round(3),
                              w: (sx - bx - 2 * gap).round(3), h: (bh - 2 * gap).round(3) })
  end

  def t_remove(a)
    doc = open_doc(a['path'])
    page = find_page(doc, a['page'])
    ents = page_entities(page)
    picked = if a['indexes']
               a['indexes'].map { |i| ents[i.to_i] }.compact
             elsif a['type']
               ents.select { |e| e.class.name.sub('Layout::', '').casecmp?(a['type'].to_s) }
             elsif a['layer']
               ents.select { |e| (e.layer_instance.definition.name rescue nil) == a['layer'].to_s }
             elsif a['all']
               ents
             else
               raise 'Say what to remove: indexes, type, layer, or all: true'
             end
    picked.each { |e| doc.remove_entity(e) }
    save!(doc, a['path']).merge(removed: picked.size)
  end

  def t_export_pdf(a)
    doc = open_doc(a['path'])
    pdf = a['pdf'].to_s
    pdf = a['path'].to_s.sub(/\.layout\z/i, '') + '.pdf' if pdf.empty?
    n = pages_of(doc).size
    opts = { 'start_page' => (a['start_page'] || 1).to_i, 'end_page' => (a['end_page'] || n).to_i,
             'compress_images' => true, 'compress_quality' => 0.85 }
    opts['output_resolution'] = Layout::PageInfo::RESOLUTION_HIGH if defined?(Layout::PageInfo::RESOLUTION_HIGH)
    doc.export(pdf, opts)
    { pdf: pdf, bytes: (File.size(pdf) rescue nil), pages: "#{opts['start_page']}-#{opts['end_page']}" }
  end

  # Escape hatch: runs Ruby with `doc` (the opened Layout::Document) in scope,
  # then saves unless save: false. The value of the last expression is returned.
  def t_run_ruby(a)
    doc = open_doc(a['path'])
    b = binding
    b.local_variable_set(:doc, doc)
    result = eval(a['code'].to_s, b, 'layout_run_ruby')
    doc.save(a['path']) unless a['save'] == false
    { result: result.inspect[0, 4000] }
  end
end
