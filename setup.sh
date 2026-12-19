#!/usr/bin/env bash
set -euo pipefail

MDK_URL="https://maven.minecraftforge.net/net/minecraftforge/forge/1.20.1-47.3.0/forge-1.20.1-47.3.0-mdk.zip"

echo ">>> Download Forge MDK"
curl -fL --retry 3 -o mdk.zip "$MDK_URL"
mkdir mdk && unzip -q mdk.zip -d mdk
cp -rn mdk/. .
rm -rf mdk mdk.zip

echo ">>> Rename examplemod -> divineartifacts"
grep -rl "examplemod" --include="*.gradle" --include="*.properties" --include="*.toml" . \
  | xargs -r sed -i 's/examplemod/divineartifacts/g' || true
rm -rf src/main/java
mkdir -p src/main/java/com/example/divineartifacts/mixin

echo ">>> Patch build.gradle for Mixin"
cat > build.gradle.new <<'EOF'
buildscript {
    repositories {
        maven { url = 'https://repo.spongepowered.org/repository/maven-public/' }
    }
    dependencies {
        classpath 'org.spongepowered:mixingradle:0.7-SNAPSHOT'
    }
}
EOF
cat build.gradle >> build.gradle.new
cat >> build.gradle.new <<'EOF'

apply plugin: 'org.spongepowered.mixin'

repositories {
    maven {
        url = 'https://repo.spongepowered.org/repository/maven-public/'
        content { includeGroup 'org.spongepowered' }
    }
}

mixin {
    add sourceSets.main, 'divineartifacts.refmap.json'
    config 'divineartifacts.mixins.json'
}

dependencies {
    annotationProcessor 'org.spongepowered:mixin:0.8.5:processor'
}
EOF
mv build.gradle.new build.gradle

echo ">>> Write sources"
cat > src/main/java/com/example/divineartifacts/DivineArtifacts.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.item.CreativeModeTabs;
import net.minecraft.world.item.Item;
import net.minecraftforge.event.BuildCreativeModeTabContentsEvent;
import net.minecraftforge.eventbus.api.IEventBus;
import net.minecraftforge.fml.common.Mod;
import net.minecraftforge.fml.javafmlmod.FMLJavaModLoadingContext;
import net.minecraftforge.registries.DeferredRegister;
import net.minecraftforge.registries.ForgeRegistries;
import net.minecraftforge.registries.RegistryObject;

@Mod(DivineArtifacts.MODID)
public class DivineArtifacts {
    public static final String MODID = "divineartifacts";

    public static final DeferredRegister<Item> ITEMS =
            DeferredRegister.create(ForgeRegistries.ITEMS, MODID);

    public static final RegistryObject<Item> ANNIHILATION = ITEMS.register("annihilation_blade",
            () -> new AnnihilationBladeItem(new Item.Properties().stacksTo(1).fireResistant()));

    public DivineArtifacts() {
        IEventBus bus = FMLJavaModLoadingContext.get().getModEventBus();
        ITEMS.register(bus);
        bus.addListener(this::buildCreativeTab);
    }

    private void buildCreativeTab(BuildCreativeModeTabContentsEvent event) {
        if (event.getTabKey() == CreativeModeTabs.COMBAT) {
            event.accept(ANNIHILATION.get());
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/BladeUtil.java <<'EOF'
package com.example.divineartifacts;

import com.example.divineartifacts.mixin.EntityAccessor;
import com.example.divineartifacts.mixin.LivingEntityAccessor;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.EntityType;
import net.minecraft.world.entity.LightningBolt;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.level.Level;
import net.minecraft.world.phys.Vec3;

public final class BladeUtil {
    private static final ThreadLocal<Boolean> EXECUTING = ThreadLocal.withInitial(() -> false);

    private BladeUtil() {}

    public static boolean holding(Player p) {
        return p.getMainHandItem().getItem() instanceof AnnihilationBladeItem
            || p.getOffhandItem().getItem() instanceof AnnihilationBladeItem;
    }

    public static boolean executing() { return EXECUTING.get(); }
    public static void begin() { EXECUTING.set(true); }
    public static void end() { EXECUTING.set(false); }

    public static void strike(Level level, Vec3 pos, boolean visualOnly) {
        LightningBolt bolt = EntityType.LIGHTNING_BOLT.create(level);
        if (bolt != null) {
            bolt.moveTo(pos);
            bolt.setVisualOnly(visualOnly);
            level.addFreshEntity(bolt);
        }
    }

    public static void erase(Entity target) {
        begin();
        try {
            if (target instanceof LivingEntity living) {
                living.invulnerableTime = 0;
                living.hurt(living.level().damageSources().genericKill(), Float.MAX_VALUE);
                if (!target.isRemoved()) {
                    living.getEntityData().set(LivingEntityAccessor.da$healthId(), 0.0f);
                    if (living instanceof Player) {
                        living.die(living.level().damageSources().genericKill());
                    }
                }
            }
            if (!target.isRemoved()) {
                target.setRemoved(Entity.RemovalReason.KILLED);
            }
            ((EntityAccessor) target).da$setRemovalReason(Entity.RemovalReason.KILLED);
        } finally {
            end();
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/AnnihilationBladeItem.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.ChatFormatting;
import net.minecraft.network.chat.Component;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.sounds.SoundEvents;
import net.minecraft.sounds.SoundSource;
import net.minecraft.world.InteractionHand;
import net.minecraft.world.InteractionResultHolder;
import net.minecraft.world.effect.MobEffectInstance;
import net.minecraft.world.effect.MobEffects;
import net.minecraft.world.entity.boss.enderdragon.EndCrystal;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.item.ItemStack;
import net.minecraft.world.item.Rarity;
import net.minecraft.world.item.SwordItem;
import net.minecraft.world.item.Tiers;
import net.minecraft.world.item.TooltipFlag;
import net.minecraft.world.level.Level;
import net.minecraft.world.phys.AABB;
import org.jetbrains.annotations.Nullable;

import java.util.List;
import java.util.function.Predicate;

public class AnnihilationBladeItem extends SwordItem {

    private static final AABB WORLD_BOX =
            new AABB(-29999999, -2048, -29999999, 29999999, 2048, 29999999);

    public AnnihilationBladeItem(Properties props) {
        super(Tiers.NETHERITE, 96, 1024f, props);
    }

    @Override
    public Rarity getRarity(ItemStack stack) {
        return Rarity.EPIC;
    }

    @Override
    public boolean hurtEnemy(ItemStack stack, LivingEntity target, LivingEntity attacker) {
        if (!attacker.level().isClientSide) {
            BladeUtil.strike(attacker.level(), target.position(), true);
            BladeUtil.erase(target);
        }
        return super.hurtEnemy(stack, target, attacker);
    }

    @Override
    public InteractionResultHolder<ItemStack> use(Level level, Player player, InteractionHand hand) {
        ItemStack stack = player.getItemInHand(hand);
        if (!level.isClientSide && level.getServer() != null) {
            int count = 0;
            for (ServerLevel sl : level.getServer().getAllLevels()) {
                count += purge(sl, LivingEntity.class, e -> !(e instanceof Player) && e.isAlive());
                count += purge(sl, EndCrystal.class, e -> true);
            }
            level.playSound(null, player.blockPosition(), SoundEvents.ENDER_DRAGON_DEATH,
                    SoundSource.PLAYERS, 3.0f, 0.6f);
            player.displayClientMessage(Component.translatable(
                    "item.divineartifacts.annihilation_blade.judgement", count), true);
            player.getCooldowns().addCooldown(this, 100);
        }
        return InteractionResultHolder.sidedSuccess(stack, level.isClientSide);
    }

    private <T extends Entity> int purge(ServerLevel sl, Class<T> cls, Predicate<T> filter) {
        List<T> list = sl.getEntitiesOfClass(cls, WORLD_BOX, filter);
        for (T e : list) BladeUtil.erase(e);
        return list.size();
    }

    @Override
    public void inventoryTick(ItemStack stack, Level level, Entity entity, int slot, boolean selected) {
        if (selected && !level.isClientSide && entity instanceof Player player) {
            player.addEffect(new MobEffectInstance(MobEffects.FIRE_RESISTANCE, 40, 0, true, false));
        }
    }

    @Override
    public boolean isFoil(ItemStack stack) {
        return true;
    }

    @Override
    public void appendHoverText(ItemStack stack, @Nullable Level level, List<Component> tooltip, TooltipFlag flag) {
        tooltip.add(Component.translatable("item.divineartifacts.annihilation_blade.desc1").withStyle(ChatFormatting.GRAY));
        tooltip.add(Component.translatable("item.divineartifacts.annihilation_blade.desc2").withStyle(ChatFormatting.GRAY));
        tooltip.add(Component.translatable("item.divineartifacts.annihilation_blade.desc3").withStyle(ChatFormatting.GRAY));
        tooltip.add(Component.translatable("item.divineartifacts.annihilation_blade.desc4").withStyle(ChatFormatting.GOLD));
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/BladeAttackHandler.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.item.ItemStack;
import net.minecraftforge.entity.PartEntity;
import net.minecraftforge.event.entity.player.AttackEntityEvent;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.minecraftforge.fml.common.Mod;

@Mod.EventBusSubscriber(modid = DivineArtifacts.MODID)
public class BladeAttackHandler {

    @SubscribeEvent
    public static void onAttack(AttackEntityEvent event) {
        Player player = event.getEntity();
        if (player.level().isClientSide) return;

        ItemStack stack = player.getMainHandItem();
        if (!(stack.getItem() instanceof AnnihilationBladeItem)) return;

        Entity target = event.getTarget();
        if (target instanceof PartEntity<?> part) target = part.getParent();
        if (target == player || !target.isAlive()) return;

        BladeUtil.strike(player.level(), target.position(), true);
        BladeUtil.erase(target);
        event.setCanceled(true);
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/BladeTickHandler.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.phys.AABB;
import net.minecraftforge.event.TickEvent;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.minecraftforge.fml.common.Mod;

import java.util.List;

@Mod.EventBusSubscriber(modid = DivineArtifacts.MODID)
public class BladeTickHandler {

    @SubscribeEvent
    public static void onPlayerTick(TickEvent.PlayerTickEvent e) {
        if (e.phase != TickEvent.Phase.END) return;
        Player p = e.player;
        if (p.level().isClientSide || !BladeUtil.holding(p)) return;

        if (p.getHealth() < p.getMaxHealth()) p.setHealth(p.getMaxHealth());
        p.invulnerableTime = 0;
        p.hurtTime = 0;
        p.clearFire();
        p.setRemainingFireTicks(0);
        p.fallDistance = 0f;
        p.removeAllEffects();
        p.getFoodData().setFoodLevel(20);
        p.getFoodData().setSaturation(20f);

        AABB aura = p.getBoundingBox().inflate(128.0);
        List<LivingEntity> near = p.level().getEntitiesOfClass(LivingEntity.class, aura,
                entity -> entity != p && entity.isAlive());
        for (LivingEntity entity : near) BladeUtil.erase(entity);
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/BladeDefenseHandler.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.entity.player.Player;
import net.minecraftforge.event.entity.living.LivingAttackEvent;
import net.minecraftforge.event.entity.living.LivingDamageEvent;
import net.minecraftforge.event.entity.living.LivingDeathEvent;
import net.minecraftforge.event.entity.living.LivingHurtEvent;
import net.minecraftforge.event.entity.living.LivingKnockBackEvent;
import net.minecraftforge.event.entity.living.MobEffectEvent;
import net.minecraftforge.eventbus.api.EventPriority;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.minecraftforge.fml.common.Mod;

@Mod.EventBusSubscriber(modid = DivineArtifacts.MODID)
public class BladeDefenseHandler {

    private static boolean shielded(Player p) {
        return !BladeUtil.executing() && BladeUtil.holding(p);
    }

    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onAttack(LivingAttackEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onHurt(LivingHurtEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onDamage(LivingDamageEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onDeath(LivingDeathEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) {
            e.setCanceled(true);
            e.getEntity().setHealth(e.getEntity().getMaxHealth());
        }
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onKnockBack(LivingKnockBackEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onEffectAdded(MobEffectEvent.Added e) {
        if (e.getEntity() instanceof Player p && shielded(p)
                && !e.getEffectInstance().getEffect().isBeneficial()) {
            e.setCanceled(true);
        }
    }
}
EOF

echo ">>> Write mixins"
cat > src/main/java/com/example/divineartifacts/mixin/EntityAccessor.java <<'EOF'
package com.example.divineartifacts.mixin;

import net.minecraft.world.entity.Entity;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.gen.Accessor;

@Mixin(Entity.class)
public interface EntityAccessor {
    @Accessor("removalReason")
    void da$setRemovalReason(Entity.RemovalReason reason);
}
EOF

cat > src/main/java/com/example/divineartifacts/mixin/LivingEntityAccessor.java <<'EOF'
package com.example.divineartifacts.mixin;

import net.minecraft.network.syncher.EntityDataAccessor;
import net.minecraft.world.entity.LivingEntity;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.gen.Accessor;

@Mixin(LivingEntity.class)
public interface LivingEntityAccessor {
    @Accessor("DATA_HEALTH_ID")
    static EntityDataAccessor<Float> da$healthId() {
        throw new AssertionError();
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/mixin/LivingEntityMixin.java <<'EOF'
package com.example.divineartifacts.mixin;

import com.example.divineartifacts.BladeUtil;
import net.minecraft.world.damagesource.DamageSource;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.player.Player;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

@Mixin(LivingEntity.class)
public abstract class LivingEntityMixin {

    @Inject(method = "hurt", at = @At("HEAD"), cancellable = true)
    private void da$blockDamage(DamageSource source, float amount, CallbackInfoReturnable<Boolean> cir) {
        LivingEntity self = (LivingEntity) (Object) this;
        if (!BladeUtil.executing() && self instanceof Player p && BladeUtil.holding(p)) {
            cir.setReturnValue(false);
        }
    }

    @Inject(method = "setHealth", at = @At("HEAD"), cancellable = true)
    private void da$lockHealth(float amount, CallbackInfo ci) {
        LivingEntity self = (LivingEntity) (Object) this;
        if (!BladeUtil.executing() && self instanceof Player p && BladeUtil.holding(p)
                && amount < self.getMaxHealth()) {
            ci.cancel();
            self.setHealth(self.getMaxHealth());
        }
    }

    @Inject(method = "die", at = @At("HEAD"), cancellable = true)
    private void da$blockDeath(DamageSource source, CallbackInfo ci) {
        LivingEntity self = (LivingEntity) (Object) this;
        if (!BladeUtil.executing() && self instanceof Player p && BladeUtil.holding(p)) {
            ci.cancel();
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/mixin/PlayerMixin.java <<'EOF'
package com.example.divineartifacts.mixin;

import com.example.divineartifacts.BladeUtil;
import net.minecraft.world.damagesource.DamageSource;
import net.minecraft.world.entity.player.Player;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

@Mixin(Player.class)
public abstract class PlayerMixin {

    @Inject(method = "hurt", at = @At("HEAD"), cancellable = true)
    private void da$blockDamage(DamageSource source, float amount, CallbackInfoReturnable<Boolean> cir) {
        Player self = (Player) (Object) this;
        if (!BladeUtil.executing() && BladeUtil.holding(self)) {
            cir.setReturnValue(false);
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/mixin/EntityMixin.java <<'EOF'
package com.example.divineartifacts.mixin;

import com.example.divineartifacts.BladeUtil;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.player.Player;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(Entity.class)
public abstract class EntityMixin {

    @Inject(method = "setRemoved", at = @At("HEAD"), cancellable = true)
    private void da$blockErasure(Entity.RemovalReason reason, CallbackInfo ci) {
        Entity self = (Entity) (Object) this;
        if ((reason == Entity.RemovalReason.KILLED || reason == Entity.RemovalReason.DISCARDED)
                && !BladeUtil.executing() && self instanceof Player p && BladeUtil.holding(p)) {
            boolean vanilla = p.isDeadOrDying()
                    || (p instanceof ServerPlayer sp
                        && (sp.hasDisconnected() || !sp.getServer().isRunning()));
            if (!vanilla) ci.cancel();
        }
    }
}
EOF

echo ">>> Verify mixin sources (fail build if any missing/mismatched)"
for f in EntityAccessor EntityMixin LivingEntityAccessor LivingEntityMixin PlayerMixin; do
  p="src/main/java/com/example/divineartifacts/mixin/$f.java"
  if [ ! -f "$p" ]; then echo "ERROR: missing $p"; exit 1; fi
  if ! grep -Eq "(class|interface)[[:space:]]+$f([[:space:]]|\{)" "$p"; then
    echo "ERROR: $p does not declare $f"; exit 1
  fi
done
echo ">>> Mixin sources OK"

echo ">>> Write resources"
mkdir -p src/main/resources/META-INF
mkdir -p src/main/resources/assets/divineartifacts/lang
mkdir -p src/main/resources/assets/divineartifacts/models/item
mkdir -p src/main/resources/data/divineartifacts/recipes

cat > src/main/resources/META-INF/mods.toml <<'EOF'
modLoader="javafml"
loaderVersion="[47,)"
license="MIT"

[[mods]]
modId="divineartifacts"
version="1.5.1"
displayName="Divine Artifacts"
description='''Annihilation blade'''

[[dependencies.divineartifacts]]
modId="forge"
mandatory=true
versionRange="[47,)"
ordering="NONE"
side="BOTH"

[[dependencies.divineartifacts]]
modId="minecraft"
mandatory=true
versionRange="[1.20.1,1.21)"
ordering="NONE"
side="BOTH"

[[mixins]]
config="divineartifacts.mixins.json"
EOF

cat > src/main/resources/divineartifacts.mixins.json <<'EOF'
{
  "required": true,
  "minVersion": "0.8",
  "package": "com.example.divineartifacts.mixin",
  "compatibilityLevel": "JAVA_17",
  "refmap": "divineartifacts.refmap.json",
  "mixins": [
    "EntityAccessor",
    "EntityMixin",
    "LivingEntityAccessor",
    "LivingEntityMixin",
    "PlayerMixin"
  ],
  "injectors": { "defaultRequire": 1 }
}
EOF

cat > src/main/resources/pack.mcmeta <<'EOF'
{ "pack": { "description": "Divine Artifacts", "pack_format": 15 } }
EOF

cat > src/main/resources/assets/divineartifacts/lang/zh_cn.json <<'EOF'
{
  "item.divineartifacts.annihilation_blade": "虚空吞噬者·湮灭之刃",
  "item.divineartifacts.annihilation_blade.desc1": "被动：Tick 级先手抹除——128 格内非玩家实体每 0.05 秒被抹除",
  "item.divineartifacts.annihilation_blade.desc2": "右键：湮灭神罚——所有维度非玩家生物与末影水晶全灭（冷却 5 秒）",
  "item.divineartifacts.annihilation_blade.desc3": "手持：Mixin 绝对防御，免疫伤害/抹除/击退/负面 · 无攻击间隔",
  "item.divineartifacts.annihilation_blade.desc4": "攻击：直写血量 + 字段级抹除，无视任何护甲与锁血",
  "item.divineartifacts.annihilation_blade.judgement": "湮灭神罚：全维度 %s 个存在被抹除"
}
EOF

cat > src/main/resources/assets/divineartifacts/lang/en_us.json <<'EOF'
{
  "item.divineartifacts.annihilation_blade": "Void Devourer: Blade of Annihilation",
  "item.divineartifacts.annihilation_blade.desc1": "Passive: tick-level erasure within 128 blocks",
  "item.divineartifacts.annihilation_blade.desc2": "Use: erase all non-player mobs and end crystals in ALL dimensions (5s)",
  "item.divineartifacts.annihilation_blade.desc3": "Held: absolute defense - no damage/erasure/knockback/harmful effects",
  "item.divineartifacts.annihilation_blade.desc4": "Hit: direct health write + field-level erasure",
  "item.divineartifacts.annihilation_blade.judgement": "Annihilation: %s entities erased across all dimensions"
}
EOF

cat > src/main/resources/assets/divineartifacts/models/item/annihilation_blade.json <<'EOF'
{
  "parent": "minecraft:item/handheld",
  "textures": { "layer0": "minecraft:item/netherite_sword" }
}
EOF

cat > src/main/resources/data/divineartifacts/recipes/annihilation_blade.json <<'EOF'
{
  "type": "minecraft:crafting_shaped",
  "pattern": ["E", "N", "B"],
  "key": {
    "E": { "item": "minecraft:echo_shard" },
    "N": { "item": "minecraft:nether_star" },
    "B": { "item": "minecraft:netherite_sword" }
  },
  "result": { "item": "divineartifacts:annihilation_blade" }
}
EOF

echo ">>> Done"
