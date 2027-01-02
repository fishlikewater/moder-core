pub(all) enum PromptLayer {
  Core
  Override
  Invariant
  Host
  Workspace
  Skills
}

fn PromptLayer::order(self : PromptLayer) -> Int {
  match self {
    Core | Override => 0
    Invariant => 1
    Workspace => 2
    Skills => 3
    Host => 4
  }
}

pub(all) struct PromptBlock {
  id : String
  layer : PromptLayer
  heading : String
  content : String
}

pub(all) struct PromptPlan {
  blocks : Array[PromptBlock]
}

pub fn PromptBlock::new(
  id : String,
  layer : PromptLayer,
  heading : String,
  content : String,
) -> PromptBlock {
  { id: id, layer: layer, heading: heading, content: content }
}

pub fn PromptBlock::render(self : PromptBlock) -> String {
  if self.content.trim().is_empty() {
    return ""
  }
  if self.heading.trim().is_empty() {
    return self.content
  }
  self.heading + ":\n" + self.content
}

pub fn PromptPlan::new() -> PromptPlan {
  { blocks: [] }
}

pub fn PromptPlan::push(self : PromptPlan, block : PromptBlock) -> Unit {
  if block.content.trim().is_empty() {
    return
  }
  for existing in self.blocks {
    if existing.id == block.id {
      return
    }
  }
  self.blocks.push(block)
  let mut index = self.blocks.length() - 1
  while index > 0 && self.blocks[index - 1].layer.order() > self.blocks[index].layer.order() {
    let current = self.blocks[index]
    self.blocks[index] = self.blocks[index - 1]
    self.blocks[index - 1] = current
    index -= 1
  }
}

pub fn PromptPlan::render(self : PromptPlan) -> String {
  let builder = StringBuilder()
  for block in self.blocks {
    let rendered = block.render()
    if rendered.is_empty() {
      continue
    }
    if !builder.is_empty() {
      builder.write_string("\n\n")
    }
    builder.write_string(rendered)
  }
  builder.to_string()
}

pub fn PromptPlan::render_rank(self : PromptPlan, rank : Int) -> String {
  let builder = StringBuilder()
  for block in self.blocks {
    if block.layer.order() != rank {
      continue
    }
    let rendered = block.render()
    if rendered.is_empty() {
      continue
    }
    if !builder.is_empty() {
      builder.write_string("\n\n")
    }
    builder.write_string(rendered)
  }
  builder.to_string()
}

pub fn PromptPlan::block_ids(self : PromptPlan) -> Array[String] {
  let ids : Array[String] = []
  for block in self.blocks {
    ids.push(block.id)
  }
  ids
}

pub fn host_context_block(text : String) -> PromptBlock {
  PromptBlock::new("host.context", PromptLayer::Host, "", text)
}

pub fn workspace_instructions_block(text : String) -> PromptBlock {
  PromptBlock::new(
    "workspace.instructions",
    PromptLayer::Workspace,
    "Workspace instructions",
    text.trim().to_owned(),
  )
}

pub fn skills_catalog_block(text : String) -> PromptBlock {
  PromptBlock::new(
    "skills.catalog",
    PromptLayer::Skills,
    "Skills catalog",
    text.trim().to_owned(),
  )
}
