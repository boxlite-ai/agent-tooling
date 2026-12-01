# A separately tracked defect names a verified target, stable ID, severity and both observations.
def target_defects_valid($targets):
  type=="array" and length<=32 and all(.[];
    keys==["baseline","candidate","id","rationale","severity","target_index","tip"] and (.severity | IN("critical","high","low","nit"))
    and all(.id,.baseline,.candidate,.rationale; type=="string" and length>0 and length<=500 and (test("[[:cntrl:]]")|not))
    and (.target_index | type=="number" and .>=0 and .==floor)
    and (.tip | type=="string") and .tip==$targets[.target_index].tip)
  and (map([.target_index,.id]) | length==(unique|length));

def reassesses_target_defects($previous):
  . as $review | all($previous[]; . as $old |
    any($review.target_defects[]?; .id==$old.id and .severity==$old.severity)
    or any($review.findings[]?, $review.advisories[]?; contains("["+$old.id+"]") and contains("Evidence:")));
