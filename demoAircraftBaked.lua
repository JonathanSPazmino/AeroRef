demoAircraftBakedOverrides = {
   ["ELECTRICAL"] = {
      ["attributionRules"] = {};
      ["voltageColors"] = {};
      ["wires"] = {
         [1] = {
            ["defaultColor"] = {
               [1] = 0.75;
               [2] = 0.75;
               [3] = 0.75;
               [4] = 1;
            };
            ["fromElementId"] = "BATTERY_1";
            ["toElementId"] = "BUS_2";
            ["pumpedDirection"] = "forward";
            ["predictedColor"] = {
               [1] = 1;
               [2] = 0;
               [3] = 0;
               [4] = 1;
            };
            ["_colorBlend"] = {
               ["to"] = {
                  [1] = 1;
                  [2] = 0;
                  [3] = 0;
                  [4] = 1;
               };
            };
            ["id"] = "BATTERY_1_to_BUS_2";
            ["fromTerminal"] = 1;
            ["leakPressure"] = 28;
            ["leaking"] = true;
         };
         [2] = {
            ["predictedColor"] = {
               [1] = 1;
               [2] = 0;
               [3] = 0;
               [4] = 1;
            };
            ["fromElementId"] = "BUS_2";
            ["defaultColor"] = {
               [1] = 0.75;
               [2] = 0.75;
               [3] = 0.75;
               [4] = 1;
            };
            ["toElementId"] = "SWITCH_3";
            ["_colorBlend"] = {
               ["to"] = {
                  [1] = 1;
                  [2] = 0;
                  [3] = 0;
                  [4] = 1;
               };
            };
            ["toTerminal"] = 1;
            ["id"] = "BUS_2_to_SWITCH_3";
         };
         [3] = {
            ["predictedColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["id"] = "SWITCH_3_to_BUS_4";
            ["defaultColor"] = {
               [1] = 0.75;
               [2] = 0.75;
               [3] = 0.75;
               [4] = 1;
            };
            ["fromTerminal"] = 2;
            ["fromElementId"] = "SWITCH_3";
            ["toElementId"] = "BUS_4";
         };
      };
      ["annunciators"] = {};
      ["rules"] = {
         ["SWITCH_3"] = {
            ["status"] = "noRule";
            ["reason"] = "insufficient_examples";
            ["exampleCount"] = 0;
         };
      };
      ["name"] = "Electrical System";
      ["controls"] = {
         [1] = {
            ["defaultColor"] = {
               [1] = 0.75;
               [2] = 0.75;
               [3] = 0.75;
               [4] = 1;
            };
            ["componentType"] = "gate";
            ["groundDependent"] = "OFF";
            ["radiusScale"] = 0.20960899259948;
            ["colorDarkenMul"] = 1;
            ["numDetents"] = 2;
            ["positions"] = {
               [2] = "CLOSED";
               [1] = "OPEN";
            };
            ["detentIndex"] = 0;
            ["x"] = 0.57537668468557;
            ["y"] = 0.49409289924908;
            ["terminals"] = {
               [2] = {
                  ["exitY"] = 1;
                  ["y"] = 0.42;
                  ["x"] = 0;
                  ["exitX"] = 0;
               };
               [1] = {
                  ["exitY"] = -1;
                  ["y"] = -0.42;
                  ["x"] = 0;
                  ["exitX"] = 0;
               };
            };
            ["id"] = "SWITCH_3";
            ["_colorBlend"] = {
               ["to"] = {
                  [1] = 0.55;
                  [2] = 0.55;
                  [3] = 0.55;
                  [4] = 1;
               };
            };
            ["rotation"] = 0;
            ["predictedColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["spritePaths"] = {
               [2] = "Sprites/control_switchClosed.png";
               [1] = "Sprites/control_switchOpen.png";
            };
            ["label"] = "Jonny Switch";
         };
      };
      ["elements"] = {
         [1] = {
            ["shapeType"] = "rect";
            ["defaultColor"] = {
               [1] = 0.75;
               [2] = 0.75;
               [3] = 0.75;
               [4] = 1;
            };
            ["componentType"] = "source";
            ["spritePath"] = "Sprites/element_battery.png";
            ["predictedColor"] = {
               [1] = 1;
               [2] = 0;
               [3] = 0;
               [4] = 1;
            };
            ["poweredColor"] = {
               [1] = 1;
               [2] = 0;
               [3] = 0;
               [4] = 1;
            };
            ["x"] = 0.47162023334882;
            ["y"] = 0.52099894821809;
            ["terminals"] = {
               [1] = {
                  ["exitY"] = -1;
                  ["y"] = -0.476;
                  ["x"] = -0.011;
                  ["exitX"] = 0;
               };
            };
            ["id"] = "BATTERY_1";
            ["properties"] = {};
            ["_colorBlend"] = {
               ["to"] = {
                  [1] = 1;
                  [2] = 0;
                  [3] = 0;
                  [4] = 1;
               };
            };
            ["rotation"] = 0;
            ["w"] = 0.018864809333953;
            ["h"] = 0.014676026710369;
            ["voltage"] = 28;
            ["label"] = "JonnyBatt";
         };
         [2] = {
            ["shapeType"] = "rect";
            ["defaultColor"] = {
               [1] = 0.75;
               [2] = 0.75;
               [3] = 0.75;
               [4] = 1;
            };
            ["componentType"] = "path";
            ["x"] = 0.49991744734975;
            ["y"] = 0.45006481911797;
            ["id"] = "BUS_2";
            ["properties"] = {};
            ["_colorBlend"] = {
               ["to"] = {
                  [1] = 1;
                  [2] = 0;
                  [3] = 0;
                  [4] = 1;
               };
            };
            ["label"] = "Jonny-bus";
            ["rotation"] = 0;
            ["w"] = 0.037729618667906;
            ["predictedColor"] = {
               [1] = 1;
               [2] = 0;
               [3] = 0;
               [4] = 1;
            };
            ["spritePath"] = "Sprites/element_bus.png";
            ["h"] = 0.0097840178069124;
         };
         [3] = {
            ["shapeType"] = "rect";
            ["defaultColor"] = {
               [1] = 0.75;
               [2] = 0.75;
               [3] = 0.75;
               [4] = 1;
            };
            ["componentType"] = "path";
            ["x"] = 0.56594428001859;
            ["groundDependent"] = "OFF";
            ["label"] = "BUS_4";
            ["id"] = "BUS_4";
            ["properties"] = {};
            ["_colorBlend"] = {
               ["to"] = {
                  [1] = 0.55;
                  [2] = 0.55;
                  [3] = 0.55;
                  [4] = 1;
               };
            };
            ["y"] = 0.53812097938018;
            ["rotation"] = 0;
            ["w"] = 0.037729618667906;
            ["predictedColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["spritePath"] = "Sprites/element_bus.png";
            ["h"] = 0.0097840178069124;
         };
      };
      ["systemType"] = "ELECTRICAL";
      ["snapshots"] = {};
   };
   ["FUEL"] = {
      ["annunciators"] = {};
      ["snapshots"] = {
         ["demoSw=1"] = {
            ["wires"] = {
               ["demoWire"] = {
                  [1] = 0.8;
                  [2] = 0.6;
                  [3] = 0.15;
                  [4] = 1;
               };
            };
            ["elements"] = {};
            ["timestamp"] = "2026-11-27 12:55:01";
         };
      };
      ["wires"] = {
         [1] = {
            ["id"] = "demoWire";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["fromElementId"] = "demoSrc";
            ["toElementId"] = "demoSink";
         };
      };
      ["controls"] = {
         [1] = {
            ["x"] = 0.15;
            ["label"] = "SW";
            ["numDetents"] = 2;
            ["positions"] = {
               [2] = "ON";
               [1] = "OFF";
            };
            ["detentIndex"] = 0;
            ["y"] = 0.55;
            ["callbackFunc"] = "schematicDemoSwitchChanged";
            ["id"] = "demoSw";
         };
      };
      ["name"] = "Fuel System";
      ["elements"] = {
         [2] = {
            ["shapeType"] = "circle";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Fuel OUT";
            ["h"] = 0.1;
            ["w"] = 0.14;
            ["y"] = 0.65;
            ["x"] = 0.7;
            ["id"] = "demoSink";
         };
         [1] = {
            ["shapeType"] = "rect";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Fuel SRC";
            ["h"] = 0.1;
            ["w"] = 0.16;
            ["y"] = 0.15;
            ["x"] = 0.15;
            ["id"] = "demoSrc";
         };
      };
      ["systemType"] = "FUEL";
   };
   ["HYDRAULIC"] = {
      ["annunciators"] = {};
      ["snapshots"] = {
         ["demoSw=1"] = {
            ["wires"] = {
               ["demoWire"] = {
                  [1] = 0.85;
                  [2] = 0.35;
                  [3] = 0.1;
                  [4] = 1;
               };
            };
            ["elements"] = {};
            ["timestamp"] = "2026-11-27 12:55:01";
         };
      };
      ["wires"] = {
         [1] = {
            ["id"] = "demoWire";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["fromElementId"] = "demoSrc";
            ["toElementId"] = "demoSink";
         };
      };
      ["controls"] = {
         [1] = {
            ["x"] = 0.15;
            ["label"] = "SW";
            ["numDetents"] = 2;
            ["positions"] = {
               [2] = "ON";
               [1] = "OFF";
            };
            ["detentIndex"] = 0;
            ["y"] = 0.55;
            ["callbackFunc"] = "schematicDemoSwitchChanged";
            ["id"] = "demoSw";
         };
      };
      ["name"] = "Hydraulic System";
      ["elements"] = {
         [2] = {
            ["shapeType"] = "circle";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Hydraulic OUT";
            ["h"] = 0.1;
            ["w"] = 0.14;
            ["y"] = 0.65;
            ["x"] = 0.7;
            ["id"] = "demoSink";
         };
         [1] = {
            ["shapeType"] = "rect";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Hydraulic SRC";
            ["h"] = 0.1;
            ["w"] = 0.16;
            ["y"] = 0.15;
            ["x"] = 0.15;
            ["id"] = "demoSrc";
         };
      };
      ["systemType"] = "HYDRAULIC";
   };
   ["PNEUMATICS"] = {
      ["annunciators"] = {};
      ["snapshots"] = {
         ["demoSw=1"] = {
            ["wires"] = {
               ["demoWire"] = {
                  [1] = 0.35;
                  [2] = 0.7;
                  [3] = 0.9;
                  [4] = 1;
               };
            };
            ["elements"] = {};
            ["timestamp"] = "2026-11-27 12:55:01";
         };
      };
      ["wires"] = {
         [1] = {
            ["id"] = "demoWire";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["fromElementId"] = "demoSrc";
            ["toElementId"] = "demoSink";
         };
      };
      ["controls"] = {
         [1] = {
            ["x"] = 0.15;
            ["label"] = "SW";
            ["numDetents"] = 2;
            ["positions"] = {
               [2] = "ON";
               [1] = "OFF";
            };
            ["detentIndex"] = 0;
            ["y"] = 0.55;
            ["callbackFunc"] = "schematicDemoSwitchChanged";
            ["id"] = "demoSw";
         };
      };
      ["name"] = "Bleed Air System";
      ["elements"] = {
         [2] = {
            ["shapeType"] = "circle";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Bleed Air OUT";
            ["h"] = 0.1;
            ["w"] = 0.14;
            ["y"] = 0.65;
            ["x"] = 0.7;
            ["id"] = "demoSink";
         };
         [1] = {
            ["shapeType"] = "rect";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Bleed Air SRC";
            ["h"] = 0.1;
            ["w"] = 0.16;
            ["y"] = 0.15;
            ["x"] = 0.15;
            ["id"] = "demoSrc";
         };
      };
      ["systemType"] = "PNEUMATICS";
   };
   ["PRESSURIZATION"] = {
      ["annunciators"] = {};
      ["snapshots"] = {
         ["demoSw=1"] = {
            ["wires"] = {
               ["demoWire"] = {
                  [1] = 0.55;
                  [2] = 0.8;
                  [3] = 0.7;
                  [4] = 1;
               };
            };
            ["elements"] = {};
            ["timestamp"] = "2026-11-27 12:55:01";
         };
      };
      ["wires"] = {
         [1] = {
            ["id"] = "demoWire";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["fromElementId"] = "demoSrc";
            ["toElementId"] = "demoSink";
         };
      };
      ["controls"] = {
         [1] = {
            ["x"] = 0.15;
            ["label"] = "SW";
            ["numDetents"] = 2;
            ["positions"] = {
               [2] = "ON";
               [1] = "OFF";
            };
            ["detentIndex"] = 0;
            ["y"] = 0.55;
            ["callbackFunc"] = "schematicDemoSwitchChanged";
            ["id"] = "demoSw";
         };
      };
      ["name"] = "Pressurization System";
      ["elements"] = {
         [2] = {
            ["shapeType"] = "circle";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Pressurization OUT";
            ["h"] = 0.1;
            ["w"] = 0.14;
            ["y"] = 0.65;
            ["x"] = 0.7;
            ["id"] = "demoSink";
         };
         [1] = {
            ["shapeType"] = "rect";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Pressurization SRC";
            ["h"] = 0.1;
            ["w"] = 0.16;
            ["y"] = 0.15;
            ["x"] = 0.15;
            ["id"] = "demoSrc";
         };
      };
      ["systemType"] = "PRESSURIZATION";
   };
   ["OXYGEN"] = {
      ["annunciators"] = {};
      ["snapshots"] = {
         ["demoSw=1"] = {
            ["wires"] = {
               ["demoWire"] = {
                  [1] = 0.25;
                  [2] = 0.75;
                  [3] = 0.35;
                  [4] = 1;
               };
            };
            ["elements"] = {};
            ["timestamp"] = "2026-11-27 12:55:01";
         };
      };
      ["wires"] = {
         [1] = {
            ["id"] = "demoWire";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["fromElementId"] = "demoSrc";
            ["toElementId"] = "demoSink";
         };
      };
      ["controls"] = {
         [1] = {
            ["x"] = 0.15;
            ["label"] = "SW";
            ["numDetents"] = 2;
            ["positions"] = {
               [2] = "ON";
               [1] = "OFF";
            };
            ["detentIndex"] = 0;
            ["y"] = 0.55;
            ["callbackFunc"] = "schematicDemoSwitchChanged";
            ["id"] = "demoSw";
         };
      };
      ["name"] = "Oxygen System";
      ["elements"] = {
         [2] = {
            ["shapeType"] = "circle";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Oxygen OUT";
            ["h"] = 0.1;
            ["w"] = 0.14;
            ["y"] = 0.65;
            ["x"] = 0.7;
            ["id"] = "demoSink";
         };
         [1] = {
            ["shapeType"] = "rect";
            ["defaultColor"] = {
               [1] = 0.55;
               [2] = 0.55;
               [3] = 0.55;
               [4] = 1;
            };
            ["label"] = "Oxygen SRC";
            ["h"] = 0.1;
            ["w"] = 0.16;
            ["y"] = 0.15;
            ["x"] = 0.15;
            ["id"] = "demoSrc";
         };
      };
      ["systemType"] = "OXYGEN";
   };
};
