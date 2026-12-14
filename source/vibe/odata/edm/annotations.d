module vibe.odata.edm.annotations;
struct ODataEntity { string setName; }
struct ODataProperty { string name = ""; }
struct ODataKey {}
struct ODataMaxLength { int value; }
